# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/client"
require "async/http/mock"
require "async/http/protocol/http11"
require "async/http/protocol/http2"
require "protocol/http2/server"
require "sus/fixtures/async/http"

require "async/queue"

describe "proxying an HTTP/2 upstream to an HTTP/1 client" do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {Async::HTTP::Protocol::HTTP11}
	
	# The upstream is a raw HTTP/2 server, so that it can send responses which {Async::HTTP::Server} would never generate.
	let(:peers) {Async::Queue.new}
	let(:upstream_endpoint) {Async::HTTP::Mock::Endpoint.new(Async::HTTP::Protocol::HTTP2, "http", "localhost", queue: peers)}
	let(:upstream) {Async::HTTP::Client.new(upstream_endpoint, retries: 1)}
	
	let(:app) do
		upstream = self.upstream
		
		Protocol::HTTP::Middleware.for do |request|
			# A proxy must remove connection-specific fields before forwarding a request (RFC 9110 Section 7.6.1), and HTTP/2 peers reject them (RFC 9113 Section 8.2.2):
			request.headers.delete("connection")
			
			# Interim responses received from the upstream are forwarded to the client using the request's interim response callback:
			upstream.call(request)
		rescue Protocol::HTTP2::StreamError
			Protocol::HTTP::Response[502, {}, ["Bad Gateway"]]
		end
	end
	
	def after(error = nil)
		upstream.close
		@upstream_task&.stop
		
		super
	end
	
	# Respond to the first upstream request with the given interim headers, optionally followed by a final response.
	def serve(interim_headers, final: true)
		@upstream_task = Async(transient: true) do
			socket = peers.dequeue
			server = ::Protocol::HTTP2::Server.new(::Protocol::HTTP2::Framer.new(socket))
			server.read_connection_preface([])
			
			stream = nil
			until stream
				frame = server.read_frame
				
				if frame.is_a?(::Protocol::HTTP2::HeadersFrame)
					stream = server.streams[frame.stream_id]
				end
			end
			
			stream.send_headers(interim_headers)
			
			if final
				stream.send_headers([[":status", "200"], ["content-length", "5"]])
				stream.send_data("Hello", ::Protocol::HTTP2::END_STREAM)
			end
			
			while true
				server.read_frame
			end
		rescue ::Protocol::HTTP2::GoawayError, EOFError, Errno::EPIPE, Errno::ECONNRESET
			# The proxy closed the connection.
		ensure
			socket&.close
		end
	end
	
	def exchange
		socket = client_endpoint.connect
		socket.write("GET / HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n")
		
		return socket.read
	ensure
		socket&.close
	end
	
	it "forwards interim responses with headers" do
		serve([[":status", "103"], ["link", "</style.css>; rel=preload"]])
		
		response = exchange
		
		expect(response).to be(:start_with?, "HTTP/1.1 103 Early Hints\r\nlink: </style.css>; rel=preload\r\n\r\nHTTP/1.1 200 OK\r\n")
		expect(response).to be(:end_with?, "\r\n\r\nHello")
	end
	
	it "forwards interim responses without headers" do
		serve([[":status", "100"]])
		
		response = exchange
		
		expect(response).to be(:start_with?, "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\n")
		expect(response).to be(:end_with?, "\r\n\r\nHello")
	end
	
	it "does not forward 101 responses without headers" do
		serve([[":status", "101"]], final: false)
		
		response = exchange
		
		expect(response).to be(:start_with?, "HTTP/1.1 502 Bad Gateway\r\n")
		expect(response).not.to be(:include?, "101")
		expect(response).to be(:end_with?, "\r\n\r\nBad Gateway")
	end
	
	it "does not forward 101 responses with headers" do
		serve([[":status", "101"], ["upgrade", "websocket"]], final: false)
		
		response = exchange
		
		expect(response).to be(:start_with?, "HTTP/1.1 502 Bad Gateway\r\n")
		expect(response).not.to be(:include?, "websocket")
		expect(response).to be(:end_with?, "\r\n\r\nBad Gateway")
	end
end
