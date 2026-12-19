# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http1/request"
require "async/http/protocol/http11"
require "sus/fixtures/async/http/server_context"
require "sus/fixtures/async/scheduler_context"
require "socket"

describe Async::HTTP::Protocol::HTTP1::Request do
	def headers
		Protocol::HTTP::Headers[[["upgrade", "websocket"], ["connection", "upgrade"]]]
	end
	
	it "extracts the upgrade header as the protocol" do
		request = subject.new(nil, nil, "localhost", "GET", "/", "HTTP/1.1", headers, nil)
		
		expect(request.protocol).to be == ["websocket"]
		expect(request.headers).not.to have_keys("upgrade")
	end
	
	it "ignores the upgrade header in HTTP/1.0 requests" do
		request = subject.new(nil, nil, "localhost", "GET", "/", "HTTP/1.0", headers, nil)
		
		expect(request.protocol).to be_nil
		expect(request.headers).not.to have_keys("upgrade")
	end
	
	with "server" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		
		let(:protocol) {Async::HTTP::Protocol::HTTP11}
		
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				Protocol::HTTP::Response[200, {}, ["protocol=#{request.protocol.inspect} upgrade=#{request.headers["upgrade"].inspect}"]]
			end
		end
		
		def get(version)
			socket = client_endpoint.connect
			socket.write("GET / #{version}\r\nhost: localhost\r\nconnection: upgrade, close\r\nupgrade: websocket\r\n\r\n")
			socket.close_write
			
			return socket.read
		ensure
			socket&.close
		end
		
		it "does not upgrade an HTTP/1.0 request" do
			response = get("HTTP/1.0")
			
			expect(response).to be =~ /\AHTTP\/1\.1 200 OK\r\n/
			expect(response).to be(:end_with?, "protocol=nil upgrade=nil")
		end
		
		it "offers an HTTP/1.1 request's upgrade protocols to the application" do
			response = get("HTTP/1.1")
			
			expect(response).to be =~ /\AHTTP\/1\.1 200 OK\r\n/
			expect(response).to be(:end_with?, "protocol=[\"websocket\"] upgrade=nil")
		end
	end
	
	with "request targets" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		
		let(:protocol) {Async::HTTP::Protocol::HTTP11}
		
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				Protocol::HTTP::Response[200, {}, ["#{request.scheme} #{request.authority} #{request.method} #{request.path}"]]
			end
		end
		
		def request(request_line)
			socket = client_endpoint.connect
			socket.write("#{request_line}\r\nhost: localhost\r\nconnection: close\r\n\r\n")
			socket.close_write
			
			return socket.read
		ensure
			socket&.close
		end
		
		it "accepts origin-form targets" do
			expect(request("GET /index?q=1 HTTP/1.1")).to be(:end_with?, "\r\n\r\nhttp localhost GET /index?q=1")
		end
		
		it "accepts absolute-form targets" do
			# The authority of the request target takes precedence over the host header:
			expect(request("GET https://example.com/index?q=1 HTTP/1.1")).to be(:end_with?, "\r\n\r\nhttps example.com GET /index?q=1")
		end
		
		it "accepts asterisk-form targets" do
			expect(request("OPTIONS * HTTP/1.1")).to be(:end_with?, "\r\n\r\nhttp localhost OPTIONS *")
		end
		
		it "rejects invalid targets" do
			response = request("GET index HTTP/1.1")
			
			expect(response).to be(:start_with?, "HTTP/1.1 400 Bad Request\r\n")
			expect(response).to be(:end_with?, "\r\n\r\nProtocol::HTTP1::BadRequest")
		end
	end
	
	with "a failure response which can't be written" do
		include Sus::Fixtures::Async::SchedulerContext
		
		let(:sockets) {Socket.pair(Socket::AF_UNIX, Socket::SOCK_STREAM)}
		let(:server) {Async::HTTP::Protocol::HTTP1::Server.new(IO::Stream(sockets.first), "HTTP/1.1")}
		
		after do
			sockets.each(&:close)
		end
		
		it "ignores the write failure" do
			messages = []
			
			mock(Console) do |mock|
				mock.replace(:debug) do |subject, message = nil, *arguments, **options|
					messages << message
				end
			end
			
			# The client sends an invalid request and goes away without reading the response:
			sockets.last.write("GET index HTTP/1.1\r\nhost: localhost\r\n\r\n")
			sockets.last.close
			
			expect do
				server.next_request
			end.to raise_exception(Protocol::HTTP1::BadRequest)
			
			expect(messages).to be(:include?, "Failed to write failure response!")
		end
	end
end
