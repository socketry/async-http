# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http1/finishable"
require "protocol/http/body/readable"

require "sus/fixtures/async/reactor_context"

describe Async::HTTP::Protocol::HTTP1::Finishable do
	include Sus::Fixtures::Async::ReactorContext
	
	# A body which fails on read, e.g. because the peer closed the connection, or the read timed out:
	let(:error) {EOFError.new("connection closed before expected length was read!")}
	let(:body) do
		failure = error
		
		Class.new(::Protocol::HTTP::Body::Readable) do
			define_method(:read) {raise failure}
		end.new
	end
	
	let(:finishable) {subject.new(body)}
	
	with "a read that fails" do
		it "closes the body" do
			expect(body).to receive(:close).with(error)
			
			expect{finishable.read}.to raise_exception(EOFError)
		end
		
		it "does not wait for the body to be closed" do
			expect{finishable.read}.to raise_exception(EOFError)
			expect(finishable).to be(:reading?)
			
			Async::Task.current.with_timeout(1) do
				finishable.wait(true)
			end
		end
		
		with "a timeout error" do
			let(:error) {IO::TimeoutError.new("read timed out")}
			
			it "does not wait for the body to be closed" do
				expect{finishable.read}.to raise_exception(IO::TimeoutError)
				
				Async::Task.current.with_timeout(1) do
					finishable.wait(true)
				end
			end
		end
	end
	
	with "a close that fails" do
		it "does not wait for the body to be closed" do
			expect(body).to receive(:close).and_raise(IOError)
			
			expect{finishable.read}.to raise_exception(IOError)
			
			Async::Task.current.with_timeout(1) do
				finishable.wait(true)
			end
		end
	end
end
