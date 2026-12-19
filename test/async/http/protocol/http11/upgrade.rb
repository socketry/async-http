# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http11"
require "async/http/body/writable"
require "protocol/http/body/streamable"
require "sus/fixtures/async/http"
require "async/promise"

describe Async::HTTP::Protocol::HTTP11 do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {subject}
	
	with "protocol upgrade" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				if request.protocol&.include?("echo")
					Protocol::HTTP::Response.new(nil, 200, Protocol::HTTP::Headers.new, request.body, "echo")
				elsif request.protocol&.include?("upcase")
					body = Protocol::HTTP::Body::Streamable.response(request) do |stream|
						while chunk = stream.read_partial
							stream.write(chunk.upcase)
							stream.flush
						end
					ensure
						stream.close
					end
					
					Protocol::HTTP::Response.new(nil, 200, Protocol::HTTP::Headers.new, body, "upcase")
				elsif request.protocol&.include?("hello")
					Protocol::HTTP::Response.new(nil, 200, Protocol::HTTP::Headers.new, Protocol::HTTP::Body::Buffered.wrap("Hello World"), "hello")
				else
					Protocol::HTTP::Response[400]
				end
			end
		end
		
		def upgrade(protocol, body = nil)
			client.call(Protocol::HTTP::Request["GET", "/", body: body, protocol: protocol])
		end
		
		it "can upgrade with a request body" do
			body = Async::HTTP::Body::Writable.new
			response = upgrade("echo", body)
			
			expect(response.status).to be == 101
			expect(response.protocol).to be == "echo"
			
			body.write("Hello World")
			body.close_write
			
			expect(response.read).to be == "Hello World"
		ensure
			response&.close
		end
		
		it "can upgrade to a streaming response body" do
			body = Async::HTTP::Body::Writable.new
			response = upgrade("upcase", body)
			
			expect(response.status).to be == 101
			expect(response.protocol).to be == "upcase"
			
			body.write("Hello World")
			body.close_write
			
			expect(response.read).to be == "HELLO WORLD"
		ensure
			response&.close
		end
		
		it "can upgrade without a request body" do
			response = upgrade("hello")
			
			expect(response.status).to be == 101
			expect(response.protocol).to be == "hello"
			expect(response.read).to be == "Hello World"
		ensure
			response&.close
		end
		
		it "doesn't upgrade unknown protocols" do
			response = upgrade("unknown")
			
			expect(response.status).to be == 400
			expect(response.protocol).to be_nil
		ensure
			response&.close
		end
	end
	
	with "legacy switching protocols response" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				if request.path == "/stream"
					body = Protocol::HTTP::Body::Streamable.response(request) do |stream|
						stream.write("Hello Stream")
					ensure
						stream.close
					end
				else
					body = Protocol::HTTP::Body::Buffered.wrap("Hello World")
				end
				
				Protocol::HTTP::Response[101, {"upgrade" => "legacy"}, body]
			end
		end
		
		it "can switch protocols with a buffered body" do
			response = client.get("/")
			
			expect(response.status).to be == 101
			expect(response.protocol).to be == "legacy"
			expect(response.read).to be == "Hello World"
		ensure
			response&.close
		end
		
		it "can switch protocols with a streaming body" do
			response = client.get("/stream")
			
			expect(response.status).to be == 101
			expect(response.protocol).to be == "legacy"
			expect(response.read).to be == "Hello Stream"
		ensure
			response&.close
		end
	end
	
	with "CONNECT" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				# Echo the tunnel using a non-streaming body:
				Protocol::HTTP::Response[200, {}, request.body]
			end
		end
		
		it "can tunnel using a buffered response body" do
			body = Async::HTTP::Body::Writable.new
			response = client.connect("localhost:80", {}, body)
			
			expect(response.status).to be == 200
			
			body.write("Hello World")
			body.close_write
			
			expect(response.read).to be == "Hello World"
		ensure
			response&.close
		end
	end
	
	with "a request body which fails" do
		let(:request_error) {Async::Promise.new}
		
		let(:app) do
			request_error = self.request_error
			
			Protocol::HTTP::Middleware.for do |request|
				begin
					request.read
				rescue => error
					request_error.resolve(error)
				end
				
				Protocol::HTTP::Response[200, {}, ["OK"]]
			end
		end
		
		let(:body) do
			Class.new(Protocol::HTTP::Body::Readable) do
				def read
					raise IOError, "Request body failed!"
				end
			end.new
		end
		
		def expect_failure(request)
			expect do
				client.call(request)
			end.to raise_exception(StandardError)
			
			# The failed connection is not reused:
			response = client.get("/")
			expect(response.read).to be == "OK"
		end
		
		it "fails the request without completing the request body" do
			expect_failure(Protocol::HTTP::Request["POST", "/", body: body])
			
			# The server must not see the incomplete request body as complete:
			expect(request_error.wait).to be_a(EOFError)
		end
		
		it "fails the upgrade" do
			expect_failure(Protocol::HTTP::Request["GET", "/", body: body, protocol: "echo"])
		end
		
		it "fails the tunnel" do
			expect_failure(Protocol::HTTP::Request["CONNECT", nil, body: body, authority: "localhost:80"])
		end
	end
end
