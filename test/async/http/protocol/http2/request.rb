# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http2"
require "async/http/mock"
require "protocol/http2/client"
require "sus/fixtures/async/scheduler_context"

describe Async::HTTP::Protocol::HTTP2::Request do
	include Sus::Fixtures::Async::SchedulerContext
	
	let(:endpoint) {Async::HTTP::Mock::Endpoint.new(Async::HTTP::Protocol::HTTP2)}
	let(:requests) {Array.new}
	
	def app(request)
		requests << request
		
		::Protocol::HTTP::Response[200, {}, ["Hello World"]]
	end
	
	def before
		super
		
		@server_task = Async do
			endpoint.run(&self.method(:app))
		end
		
		@framer = ::Protocol::HTTP2::Framer.new(endpoint.connect)
		@connection = ::Protocol::HTTP2::Client.new(@framer)
		@connection.send_connection_preface([])
	end
	
	def after(error = nil)
		@framer&.close
		@server_task&.stop
		
		super
	end
	
	let(:request_headers) do
		[
			[":scheme", "http"],
			[":method", "GET"],
			[":authority", "localhost"],
			[":path", "/"],
		]
	end
	
	# Read frames until a frame for the given stream is received.
	def read_frame_for(stream)
		while frame = @connection.read_frame
			return frame if frame.stream_id == stream.id
		end
	end
	
	def send_request(headers, flags = ::Protocol::HTTP2::END_STREAM)
		stream = @connection.create_stream
		stream.send_headers(headers, flags)
		
		return stream
	end
	
	def expect_reset(stream)
		frame = read_frame_for(stream)
		
		expect(frame).to be_a(::Protocol::HTTP2::ResetStreamFrame)
		
		return frame.unpack
	end
	
	it "can receive a valid request" do
		stream = send_request(request_headers)
		
		frame = read_frame_for(stream)
		expect(frame).to be_a(::Protocol::HTTP2::HeadersFrame)
		
		expect(requests.size).to be == 1
		
		request = requests.first
		expect(request.path).to be == "/"
		expect(request.connection).to be_a(Async::HTTP::Protocol::HTTP2::Server)
		expect(request.peer).to be_a(::Protocol::HTTP::Peer)
		expect(request.remote_address).to be_a(Addrinfo)
		expect(request.inspect).to be =~ /method=GET path=\/ version=HTTP\/2/
	end
	
	with "a request body" do
		let(:post_headers) do
			[
				[":scheme", "http"],
				[":method", "POST"],
				[":authority", "localhost"],
				[":path", "/"],
			]
		end
		
		it "treats invalid padding as a connection error" do
			stream = send_request(post_headers, 0)
			
			# Wait for the response so that the request has been fully handled:
			expect(read_frame_for(stream)).to be_a(::Protocol::HTTP2::HeadersFrame)
			
			frame = ::Protocol::HTTP2::DataFrame.new(stream.id, ::Protocol::HTTP2::PADDED, ::Protocol::HTTP2::DataFrame::TYPE, 4, "\xFFabc".b)
			@framer.write_frame(frame)
			@framer.flush
			
			while frame = @framer.read_frame
				break if frame.is_a?(::Protocol::HTTP2::GoawayFrame)
			end
			
			last_stream_id, error_code, message = frame.unpack
			expect(error_code).to be == ::Protocol::HTTP2::Error::PROTOCOL_ERROR
			expect(message).to be =~ /Invalid padding length/
		end
		
		with "an application which closes the input for writing" do
			def app(request)
				request.body.close_write
				
				super
			end
			
			it "resets the stream when more data arrives" do
				stream = send_request(post_headers, 0)
				expect(read_frame_for(stream)).to be_a(::Protocol::HTTP2::HeadersFrame)
				
				stream.send_data("Hello World")
				
				frame = nil
				while frame = read_frame_for(stream)
					break if frame.is_a?(::Protocol::HTTP2::ResetStreamFrame)
				end
				
				expect(frame.unpack).to be == ::Protocol::HTTP2::Error::INTERNAL_ERROR
			end
		end
	end
	
	with "a failure response which can't be written" do
		let(:bad_request_headers) {request_headers + [["range", "bytes=4-1"]]}
		
		it "ignores the write failure" do
			messages = []
			
			mock(Console) do |mock|
				mock.replace(:debug) do |subject, message = nil, *arguments, **options|
					messages << message
				end
			end
			
			send_request(bad_request_headers)
			@framer.close
			@framer = nil
			
			@server_task.children.each(&:wait)
			
			expect(messages).to be(:include?, "Failed to write failure response!")
			expect(requests).to be(:empty?)
		end
	end
	
	with "extended CONNECT" do
		let(:request_headers) do
			[
				[":scheme", "http"],
				[":method", "CONNECT"],
				[":authority", "localhost"],
				[":path", "/chat"],
				[":protocol", "websocket"],
			]
		end
		
		it "exposes the protocol on the request" do
			stream = send_request(request_headers)
			
			frame = read_frame_for(stream)
			expect(frame).to be_a(::Protocol::HTTP2::HeadersFrame)
			
			expect(requests.first.protocol).to be == "websocket"
		end
		
		it "rejects duplicate protocol pseudo-headers" do
			stream = send_request(request_headers + [[":protocol", "other"]])
			
			expect(expect_reset(stream)).to be == ::Protocol::HTTP2::Error::STREAM_CLOSED
			expect(requests).to be(:empty?)
		end
	end
	
	it "rejects connection-specific headers" do
		stream = send_request(request_headers + [["connection", "keep-alive"]])
		
		expect(expect_reset(stream)).to be == ::Protocol::HTTP2::Error::STREAM_CLOSED
		expect(requests).to be(:empty?)
	end
	
	it "rejects unknown pseudo-headers" do
		stream = send_request(request_headers + [[":unknown", "value"]])
		
		expect(expect_reset(stream)).to be == ::Protocol::HTTP2::Error::STREAM_CLOSED
		expect(requests).to be(:empty?)
	end
	
	it "rejects upper-case header names" do
		stream = send_request(request_headers + [["X-Upper", "value"]])
		
		expect(expect_reset(stream)).to be == ::Protocol::HTTP2::Error::STREAM_CLOSED
		expect(requests).to be(:empty?)
	end
	
	it "rejects requests without required pseudo-headers" do
		stream = send_request(request_headers.reject{|key, value| key == ":scheme"})
		
		expect(expect_reset(stream)).to be == ::Protocol::HTTP2::Error::STREAM_CLOSED
		expect(requests).to be(:empty?)
	end
end
