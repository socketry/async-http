# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http11"
require "sus/fixtures/async/http"

describe Async::HTTP::Protocol::HTTP1::Response do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {Async::HTTP::Protocol::HTTP11}
	
	let(:app) do
		Protocol::HTTP::Middleware.for do |request|
			if request.path == "/hijack"
				stream = request.hijack!
				
				# Take over the connection after sending a response without a body:
				stream.write("HTTP/1.1 204 No Content\r\n\r\n")
				stream.write("Hello World")
				stream.close
				
				nil
			else
				Protocol::HTTP::Response[200, {}, ["Hello World"]]
			end
		end
	end
	
	it "can't hijack a response with a body" do
		response = client.get("/")
		
		expect(response).not.to be(:hijack?)
		expect(response.read).to be == "Hello World"
	end
	
	it "can hijack a response without a body" do
		response = client.get("/hijack")
		
		expect(response.status).to be == 204
		expect(response).to be(:hijack?)
		
		connection = response.connection
		stream = response.hijack!
		
		expect(connection).to be(:hijacked?)
		expect(connection).not.to be(:reusable?)
		expect(stream.read).to be == "Hello World"
	ensure
		stream&.close
	end
end
