# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/client"
require "async/http/mock"
require "async/http/protocol/http2"
require "protocol/http2/server"
require "sus/fixtures/async/scheduler_context"

require "async/queue"

describe Async::HTTP::Protocol::HTTP2::Response do
	include Sus::Fixtures::Async::SchedulerContext
	
	# These tests drive a raw HTTP/2 server, so that the client can be exercised with responses which {Async::HTTP::Server} would never generate.
	let(:peers) {Async::Queue.new}
	let(:endpoint) {Async::HTTP::Mock::Endpoint.new(Async::HTTP::Protocol::HTTP2, "http", "localhost", queue: peers)}
	let(:client) {Async::HTTP::Client.new(endpoint, retries: 1)}
	let(:frames) {Array.new}
	
	# Accept a single connection, wait for the first request and yield its stream to the block.
	def serve(&block)
		@server_task = Async(transient: true) do
			socket = peers.dequeue
			framer = ::Protocol::HTTP2::Framer.new(socket)
			
			server = ::Protocol::HTTP2::Server.new(framer)
			server.read_connection_preface([])
			
			stream = nil
			until stream
				frame = server.read_frame
				
				if frame.is_a?(::Protocol::HTTP2::HeadersFrame)
					stream = server.streams[frame.stream_id]
				end
			end
			
			yield server, stream
			
			# Keep reading until the client goes away:
			while true
				frames << server.read_frame
			end
		rescue ::Protocol::HTTP2::GoawayError => error
			# The client closed the connection with an error:
			@goaway_error = error
		rescue EOFError, Errno::EPIPE, Errno::ECONNRESET
			# The client closed the connection.
		ensure
			socket&.close
		end
	end
	
	def after(error = nil)
		client.close
		@server_task&.stop
		
		super
	end
	
	it "is valid once the response headers are received" do
		serve do |server, stream|
			stream.send_headers([[":status", "204"]], ::Protocol::HTTP2::END_STREAM)
		end
		
		response = client.get("/")
		
		expect(response).to be(:valid?)
		expect(response.status).to be == 204
		expect(response.body).to be_nil
	ensure
		response&.close
	end
	
	# Accept a single connection and yield the stream of every request to the block.
	def serve_each(&block)
		@server_task = Async(transient: true) do
			socket = peers.dequeue
			server = ::Protocol::HTTP2::Server.new(::Protocol::HTTP2::Framer.new(socket))
			server.read_connection_preface([])
			
			while true
				frame = server.read_frame
				frames << frame
				
				if frame.is_a?(::Protocol::HTTP2::HeadersFrame) and stream = server.streams[frame.stream_id]
					yield server, stream
				end
			end
		rescue ::Protocol::HTTP2::GoawayError => error
			@goaway_error = error
		rescue EOFError, Errno::EPIPE, Errno::ECONNRESET
			# The client closed the connection.
		ensure
			socket&.close
		end
	end
	
	def expect_stream_error(message)
		expect do
			client.get("/")
		end.to raise_exception(::Protocol::HTTP2::StreamError, message: message).and(
			have_attributes(code: be == ::Protocol::HTTP2::Error::PROTOCOL_ERROR)
		)
		
		client.close
		@server_task.wait
		
		# Only the stream is reset, not the connection:
		reset = frames.find{|frame| frame.is_a?(::Protocol::HTTP2::ResetStreamFrame)}
		expect(reset.unpack).to be == ::Protocol::HTTP2::Error::PROTOCOL_ERROR
		expect(@goaway_error).to be_nil
	end
	
	def expect_protocol_error(message)
		expect do
			client.get("/")
		end.to raise_exception(::Protocol::HTTP2::ProtocolError, message: message)
		
		@server_task.wait
		expect(@goaway_error).to have_attributes(code: be == ::Protocol::HTTP2::Error::PROTOCOL_ERROR)
	end
	
	it "rejects responses which do not start with a status" do
		serve do |server, stream|
			stream.send_headers([["content-type", "text/plain"], [":status", "200"]], ::Protocol::HTTP2::END_STREAM)
		end
		
		expect_stream_error(be =~ /Invalid response headers/)
	end
	
	it "rejects responses without any headers" do
		serve do |server, stream|
			stream.send_headers([], ::Protocol::HTTP2::END_STREAM)
		end
		
		expect_stream_error(be =~ /Invalid response headers/)
	end
	
	["abc", "0x64", "2_00", " 200", "200 ", "+200", "20", "2000", "099", "600", "999"].each do |status|
		it "rejects the invalid status #{status.inspect}", unique: status do
			serve do |server, stream|
				stream.send_headers([[":status", status]], ::Protocol::HTTP2::END_STREAM)
			end
			
			expect_stream_error(be == "Invalid response status: #{status.inspect}")
		end
	end
	
	it "rejects 101 responses" do
		serve do |server, stream|
			stream.send_headers([[":status", "101"]])
		end
		
		interim_responses = []
		request = Protocol::HTTP::Request["GET", "/", interim_response: proc{|status, headers| interim_responses << status}]
		
		expect do
			client.call(request)
		end.to raise_exception(::Protocol::HTTP2::StreamError, message: be =~ /101 is not supported/)
		
		expect(interim_responses).to be(:empty?)
		
		client.close
		@server_task.wait
		
		reset = frames.find{|frame| frame.is_a?(::Protocol::HTTP2::ResetStreamFrame)}
		expect(reset.unpack).to be == ::Protocol::HTTP2::Error::PROTOCOL_ERROR
		expect(@goaway_error).to be_nil
	end
	
	it "rejects interim responses which end the stream" do
		serve do |server, stream|
			stream.send_headers([[":status", "103"], ["link", "</style.css>; rel=preload"]], ::Protocol::HTTP2::END_STREAM)
		end
		
		interim_responses = []
		request = Protocol::HTTP::Request["GET", "/", interim_response: proc{|status, headers| interim_responses << status}]
		
		expect do
			client.call(request)
		end.to raise_exception(::Protocol::HTTP2::StreamError, message: be =~ /Invalid interim response: 103 ended the stream/).and(
			have_attributes(code: be == ::Protocol::HTTP2::Error::PROTOCOL_ERROR)
		)
		
		expect(interim_responses).to be(:empty?)
		
		client.close
		@server_task.wait
		
		expect(@goaway_error).to be_nil
	end
	
	it "rejects an invalid interim status" do
		serve do |server, stream|
			stream.send_headers([[":status", "1_00"]])
		end
		
		expect_stream_error(be == "Invalid response status: \"1_00\"")
	end
	
	it "does not affect other streams on the connection" do
		count = 0
		
		serve_each do |server, stream|
			# The second request receives an invalid response:
			if (count += 1) == 2
				stream.send_headers([[":status", "2_00"]])
			else
				stream.send_headers([[":status", "200"]])
				stream.send_data("Hello World", ::Protocol::HTTP2::END_STREAM)
			end
		end
		
		# Establish the connection, so that the following requests are multiplexed over it in order:
		expect(client.get("/").read).to be == "Hello World"
		
		invalid = Async do
			client.get("/invalid")
		rescue => error
			error
		end
		
		response = client.get("/valid")
		
		expect(invalid.wait).to be_a(::Protocol::HTTP2::StreamError).and(
			have_attributes(message: be =~ /Invalid response status/)
		)
		
		expect(response.read).to be == "Hello World"
		expect(response.connection.streams).to be(:empty?)
		expect(@goaway_error).to be_nil
	ensure
		response&.close
	end
	
	it "rejects push promises" do
		serve do |server, stream|
			frame = ::Protocol::HTTP2::PushPromiseFrame.new(stream.id, ::Protocol::HTTP2::END_HEADERS)
			frame.pack(2, server.encode_headers([[":method", "GET"], [":path", "/pushed"], [":scheme", "http"], [":authority", "localhost"]]))
			server.write_frame(frame)
		end
		
		expect_protocol_error(be =~ /Cannot accept push promise stream/)
	end
	
	with "invalid response headers" do
		def expect_stream_reset(headers)
			serve do |server, stream|
				stream.send_headers(headers, ::Protocol::HTTP2::END_STREAM)
			end
			
			# The request fails with the header error, which is not retried, rather than an `EOFError`, which is:
			expect do
				client.get("/")
			end.to raise_exception(::Protocol::HTTP2::HeaderError)
			
			client.close
			@server_task.wait
			
			reset = frames.find{|frame| frame.is_a?(::Protocol::HTTP2::ResetStreamFrame)}
			expect(reset).not.to be_nil
			expect(reset.unpack).to be == ::Protocol::HTTP2::Error::STREAM_CLOSED
		end
		
		it "rejects connection-specific headers" do
			expect_stream_reset([[":status", "200"], ["connection", "close"]])
		end
		
		it "rejects pseudo-headers after regular headers" do
			expect_stream_reset([[":status", "200"], ["content-type", "text/plain"], [":path", "/"]])
		end
		
		it "rejects upper-case header names" do
			expect_stream_reset([[":status", "200"], ["Content-Type", "text/plain"]])
		end
		
		it "fails the body if the trailers are invalid" do
			serve do |server, stream|
				stream.send_headers([[":status", "200"]])
				stream.send_data("Hello")
				stream.send_headers([["X-Invalid", "value"]], ::Protocol::HTTP2::END_STREAM)
			end
			
			response = client.get("/")
			expect(response.status).to be == 200
			
			# The body must not look complete:
			expect do
				response.read
			end.to raise_exception(::Protocol::HTTP2::HeaderError)
		ensure
			response&.close
		end
	end
	
	it "rejects additional headers without end of stream" do
		serve do |server, stream|
			stream.send_headers([[":status", "200"], ["etag", "a"]])
			stream.send_data("Hello")
			stream.send_headers([[":status", "500"], ["etag", "b"]])
			
			# Answer any further requests on the same connection:
			while frame = server.read_frame
				frames << frame
				
				if frame.is_a?(::Protocol::HTTP2::HeadersFrame) and frame.stream_id != stream.id
					server.streams[frame.stream_id].send_headers([[":status", "200"]], ::Protocol::HTTP2::END_STREAM)
				end
			end
		end
		
		response = client.get("/")
		
		expect do
			response.read
		end.to raise_exception(::Protocol::HTTP2::StreamError, message: be =~ /additional headers/)
		
		# The response which was already returned must not be modified:
		expect(response.status).to be == 200
		expect(response.headers["etag"]).to be == "a"
		
		# The stream is reset, but the connection remains usable:
		expect(client.get("/").status).to be == 200
		
		reset = frames.find{|frame| frame.is_a?(::Protocol::HTTP2::ResetStreamFrame)}
		expect(reset.unpack).to be == ::Protocol::HTTP2::Error::PROTOCOL_ERROR
		expect(@goaway_error).to be_nil
	ensure
		response&.close
	end	
	it "ignores frames which were in flight when the stream was reset" do
		serve_each do |server, stream|
			if stream.id == 1
				stream.send_headers([[":status", "2_00"]])
				
				# The server keeps sending, as it has not yet received the reset:
				data = ::Protocol::HTTP2::DataFrame.new(stream.id)
				data.pack("Hello")
				server.write_frame(data)
				
				trailer = ::Protocol::HTTP2::HeadersFrame.new(stream.id, ::Protocol::HTTP2::END_HEADERS | ::Protocol::HTTP2::END_STREAM)
				trailer.pack(server.encode_headers([["etag", "a"]]))
				server.write_frame(trailer)
			else
				stream.send_headers([[":status", "200"], ["etag", "b"]])
				stream.send_data("Hello World", ::Protocol::HTTP2::END_STREAM)
			end
		end
		
		expect do
			client.get("/")
		end.to raise_exception(::Protocol::HTTP2::StreamError, message: be =~ /Invalid response status/)
		
		# The connection, including its HPACK state, remains usable:
		response = client.get("/")
		expect(response.headers["etag"]).to be == "b"
		expect(response.read).to be == "Hello World"
		expect(@goaway_error).to be_nil
	ensure
		response&.close
	end
end
