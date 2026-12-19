# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http1/request"
require "async/http/protocol/http11"
require "sus/fixtures/async/http/server_context"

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
end
