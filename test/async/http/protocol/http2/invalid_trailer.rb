# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http2"
require "async/http/a_protocol"

describe Async::HTTP::Protocol::HTTP2 do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {subject}
	
	with "invalid trailers" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				Protocol::HTTP::Response[200, [], request.body]
			end
		end
		
		it "rejects host header as trailer" do
			headers = ::Protocol::HTTP::Headers.new([["host", "example.com"]], 0)
			
			body = Async::HTTP::Body::Writable.new
			
			response = client.post("/", headers, body)
			
			body.write("Hello world!")
			body.close_write
			
			expect do
				response.read
			end.to raise_exception(Protocol::HTTP2::StreamError)
		end
	end
	
	with "an application reading a request with invalid trailers" do
		let(:results) {Thread::Queue.new}
		
		let(:app) do
			results = self.results
			
			Protocol::HTTP::Middleware.for do |request|
				begin
					request.read
					results << :complete
				rescue => error
					results << error.class
				end
				
				Protocol::HTTP::Response[200, [], ["OK"]]
			end
		end
		
		it "fails the request body rather than ending it as if complete" do
			headers = ::Protocol::HTTP::Headers.new([["host", "example.com"]], 0)
			
			# The application reads the whole body before responding, so write it before sending the request:
			body = Async::HTTP::Body::Writable.new
			body.write("Hello world!")
			body.close_write
			
			begin
				client.post("/", headers, body).read
			rescue Protocol::HTTP2::StreamError
				# The stream was reset.
			end
			
			expect(results.pop).to be == Protocol::HTTP2::StreamError
		end
	end
end
