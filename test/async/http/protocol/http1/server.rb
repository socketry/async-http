# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http1/server"

require "async/promise"
require "protocol/http/body/buffered"
require "protocol/http/body/wrapper"
require "sus/fixtures/async/reactor_context"
require "socket"

describe Async::HTTP::Protocol::HTTP1::Server do
	include Sus::Fixtures::Async::ReactorContext
	
	let(:server_class) do
		Class.new(subject) do
			attr :next_request_count
			
			def initialize(error = nil)
				super(nil, "HTTP/1.1")
				
				@error = error
				@next_request_count = 0
				@request = Async::HTTP::Protocol::HTTP1::Request.new(
					self,
					nil,
					"localhost",
					"GET",
					"/",
					"HTTP/1.1",
					Protocol::HTTP::Headers.new,
					nil,
				)
			end
			
			def next_request
				@next_request_count += 1
				
				request = @request
				@request = nil
				return request
			end
			
			def write_response(...)
			end
			
			def write_body(...)
				if @error
					raise Protocol::HTTP::RemoteError, @error.message, cause: @error
				end
			end
			
			def hijacked?
				false
			end
		end
	end
	
	let(:body_closed) {Async::Promise.new}
	
	let(:body) do
		body_closed = self.body_closed
		
		Class.new(Protocol::HTTP::Body::Wrapper) do
			define_method(:close) do |error = nil|
				body_closed.resolve(error)
				super(error)
			end
		end.new(Protocol::HTTP::Body::Buffered.wrap("Hello World"))
	end
	
	[Errno::EPIPE, Errno::ECONNRESET].each do |error_class|
		it "handles #{error_class} reported as a remote error", unique: error_class.name do
			error = error_class.new
			server = server_class.new(error)
			
			server.each do
				Protocol::HTTP::Response[200, {}, body]
			end
			
			expect(server.next_request_count).to be == 1
			
			expect(body_closed.wait).to be_a(Protocol::HTTP::RemoteError).and(
				have_attributes(cause: be_equal(error))
			)
		end
	end
	
	it "propagates errors raised while generating the response" do
		server = server_class.new
		
		expect do
			server.each do
				raise Errno::EPIPE
			end
		end.to raise_exception(Errno::EPIPE)
	end
	
	with "#next_request" do
		let(:sockets) {Socket.pair(Socket::AF_UNIX, Socket::SOCK_STREAM)}
		let(:server) {subject.new(IO::Stream(sockets.first), "HTTP/1.1")}
		
		after do
			sockets.each(&:close)
		end
		
		# If `#next_request` busy-waits instead of suspending, no other fiber can run (not even a timeout), so interrupt it from another thread so that the test fails rather than hangs.
		def around(&block)
			thread = Thread.current
			finished = Thread::Queue.new
			
			watchdog = Thread.new do
				unless finished.pop(timeout: 10)
					thread.raise(RuntimeError, "Test did not finish, #next_request may not have suspended!")
				end
			end
			
			super
		ensure
			finished&.push(true)
			watchdog&.join
		end
		
		def respond
			server.write_response("HTTP/1.1", 200, {})
			server.write_body("HTTP/1.1", nil)
		end
		
		it "waits for the current request to complete before reading the next request" do
			sockets.last.write("GET /1 HTTP/1.1\r\nhost: localhost\r\n\r\n" * 3)
			
			request = server.next_request
			expect(request.path).to be == "/1"
			
			2.times do
				next_request = Async{server.next_request}
				expect(next_request).not.to be(:finished?)
				
				respond
				
				request = next_request.wait
				expect(request.path).to be == "/1"
			end
		end
		
		it "stops waiting when the connection is closed" do
			sockets.last.write("GET /1 HTTP/1.1\r\nhost: localhost\r\n\r\n")
			
			expect(server.next_request.path).to be == "/1"
			
			next_request = Async{server.next_request}
			expect(next_request).not.to be(:finished?)
			
			server.close
			
			expect(next_request.wait).to be_nil
		end
		
		it "stops waiting when the connection is closed from another thread" do
			sockets.last.write("GET /1 HTTP/1.1\r\nhost: localhost\r\n\r\n")
			
			expect(server.next_request.path).to be == "/1"
			
			next_request = Async{server.next_request}
			expect(next_request).not.to be(:finished?)
			
			Thread.new{server.close}.join
			
			expect(next_request.wait).to be_nil
		end
		
		with "a connection which is closed by another thread while checking its state" do
			let(:server) do
				Class.new(subject) do
					attr_accessor :checking_state
					
					# Simulate the connection being closed by another thread after `#idle?` and `#closed?` were checked, but before waiting:
					def hijacked?
						result = super
						
						if checking_state = @checking_state
							@checking_state = nil
							checking_state.call
						end
						
						return result
					end
				end.new(IO::Stream(sockets.first), "HTTP/1.1")
			end
			
			it "stops waiting" do
				sockets.last.write("GET /1 HTTP/1.1\r\nhost: localhost\r\n\r\n")
				
				expect(server.next_request.path).to be == "/1"
				
				server.checking_state = proc{Thread.new{server.close}.join}
				
				next_request = Async{server.next_request}
				
				expect(next_request.wait).to be_nil
			end
		end
	end
end
