# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http11"
require "sus/fixtures/async/http/server_context"

require "protocol/http/body/buffered"

# The server reads the next request only once the request body has been consumed or closed, which may happen in another task or thread after the response has been sent.
describe Async::HTTP::Protocol::HTTP1::Server do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {Async::HTTP::Protocol::HTTP11}
	
	# Large enough to span several reads:
	let(:payload) {"x" * 128 * 1024}
	let(:count) {3}
	
	# The client port of each request, to tell whether requests share a connection:
	let(:ports) {Thread::Queue.new}
	let(:bodies) {Thread::Queue.new}
	
	def post_all
		count.times do
			response = client.post("/", {}, Protocol::HTTP::Body::Buffered.wrap(payload))
			
			expect(response.status).to be == 200
			expect(response.read).to be == "OK"
		ensure
			response&.close
		end
		
		return Array.new(count){ports.pop}
	end
	
	# Start reading the body in the background, and wait until the first chunk has been read, so that the server knows the body is being read when the response completes.
	def read_in_background(body, &block)
		started = Thread::Queue.new
		
		reader = proc do
			chunk = body.read
			started << true
			block.call(chunk)
		rescue => error
			started << error
		end
		
		yield_background(&reader)
		
		result = started.pop
		raise result if result.is_a?(Exception)
	end
	
	def self.reading_on(description, &background)
		with "a body read by another #{description}" do
			define_method(:yield_background, &background)
			
			let(:app) do
				Protocol::HTTP::Middleware.for do |request|
					ports << request.remote_address.ip_port
					body = request.body
					
					read_in_background(body) do |chunk|
						bodies << (chunk + body.join.to_s)
					end
					
					Protocol::HTTP::Response[200, {}, ["OK"]]
				end
			end
			
			it "reads each request on the same connection" do
				expect(post_all.uniq.size).to be == 1
				expect(Array.new(count){bodies.pop}).to be == [payload] * count
			end
		end
		
		with "a body closed early by another #{description}" do
			define_method(:yield_background, &background)
			
			let(:app) do
				Protocol::HTTP::Middleware.for do |request|
					ports << request.remote_address.ip_port
					body = request.body
					
					read_in_background(body) do |chunk|
						body.close
					end
					
					Protocol::HTTP::Response[200, {}, ["OK"]]
				end
			end
			
			it "closes the connection and reads the next request on a new one" do
				expect(post_all.uniq.size).to be == count
			end
		end
	end
	
	reading_on("task") do |&block|
		Async(&block)
	end
	
	reading_on("thread") do |&block|
		Thread.new(&block)
	end
	
	with "a body which is never read" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				ports << request.remote_address.ip_port
				
				Protocol::HTTP::Response[200, {}, ["OK"]]
			end
		end
		
		it "discards the body and reads each request on the same connection" do
			expect(post_all.uniq.size).to be == 1
		end
	end
end
