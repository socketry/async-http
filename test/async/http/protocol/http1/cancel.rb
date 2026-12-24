# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Omar Fahlevi Munandar.

require "async/http/protocol/http11"
require "async/promise"
require "async/condition"
require "protocol/http/body/readable"
require "protocol/http/body/buffered"
require "sus/fixtures/async/http"

# A request body which writes a prefix, then waits until the test allows the remainder to be sent. This keeps the HTTP/1 body writer blocked in `#call` until the caller has been cancelled.
class GatedRequestBody < Protocol::HTTP::Body::Readable
	PREFIX = "A" * 16
	REMAINDER = "B" * 1024
	
	def initialize(gate)
		@gate = gate
		@state = :prefix
	end
	
	def length
		PREFIX.bytesize + REMAINDER.bytesize
	end
	
	def read
		case @state
		when :prefix
			@state = :remainder
			PREFIX
		when :remainder
			@gate.wait
			@state = :done
			REMAINDER
		end
	end
end

describe Async::HTTP::Protocol::HTTP1::Client do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {Async::HTTP::Protocol::HTTP11}
	
	with "a cancelled request with a streaming body" do
		let(:gate) {Async::Condition.new}
		let(:started) {Async::Promise.new}
		let(:received) {Async::Promise.new}
		
		let(:app) do
			started = self.started
			received = self.received
			
			Protocol::HTTP::Middleware.for do |request|
				total = 0
				
				begin
					while chunk = request.body&.read
						total += chunk.bytesize
						started.resolve(true) unless started.resolved?
					end
				rescue
					# The client abandoned the request, so the body is incomplete.
				ensure
					received.resolve(total)
				end
				
				Protocol::HTTP::Response[200, {}, ["OK"]]
			end
		end
		
		it "closes the connection and stops sending the abandoned body" do
			body_length = GatedRequestBody::PREFIX.bytesize + GatedRequestBody::REMAINDER.bytesize
			ensure_available = nil
			ensure_reusable = nil
			ensure_received = nil
			
			caller = Async do
				begin
					client.post("/", {}, GatedRequestBody.new(gate))
				ensure
					resource = client.pool.resources.keys.first
					ensure_available = client.pool.available?
					ensure_reusable = resource&.reusable?
					
					# Yield while unwinding so a still-running body writer can finish:
					gate.signal
					ensure_received = received.wait
				end
			end
			
			started.wait
			caller.cancel
			caller.wait
			
			expect(ensure_received).to be < body_length
			expect(ensure_available).to be == false
			expect(ensure_reusable).to be_nil.or(be == false)
			
			response = client.get("/")
			expect(response.read).to be == "OK"
		ensure
			response&.close
		end
	end
	
	with "a successful request" do
		let(:ports) {[]}
		
		let(:app) do
			ports = self.ports
			
			Protocol::HTTP::Middleware.for do |request|
				ports << request.remote_address.ip_port
				request.body&.join
				
				Protocol::HTTP::Response[200, {}, ["OK"]]
			end
		end
		
		it "reuses the persistent connection" do
			2.times do
				response = client.post("/", {}, Protocol::HTTP::Body::Buffered.wrap("Hello World"))
				expect(response.read).to be == "OK"
			ensure
				response&.close
			end
			
			expect(ports.uniq.size).to be == 1
		end
	end
end
