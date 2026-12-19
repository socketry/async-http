# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http1/finishable"
require "protocol/http/body/buffered"
require "sus/fixtures/async/reactor_context"

describe Async::HTTP::Protocol::HTTP1::Finishable do
	include Sus::Fixtures::Async::ReactorContext
	
	let(:body) {Protocol::HTTP::Body::Buffered.new(["Hello", " ", "World"])}
	let(:finishable) {subject.new(body)}
	
	it "tracks whether the body is being read" do
		expect(finishable).not.to be(:reading?)
		
		expect(finishable.read).to be == "Hello"
		expect(finishable).to be(:reading?)
	end
	
	it "discards the body if it was not read" do
		finishable.wait(true)
		
		expect(body).to be(:empty?)
	end
	
	it "closes the body if it was not read and the connection is not persistent" do
		expect(body).to receive(:close)
		
		finishable.wait(false)
	end
	
	it "waits for the body to be closed if it is being read" do
		finishable.read
		
		waiting = Async do
			finishable.wait
		end
		
		expect(waiting).not.to be(:finished?)
		
		finishable.close
		waiting.wait
		
		expect(waiting).to be(:completed?)
	end
	
	it "includes the state in the inspection" do
		expect(finishable.inspect).to be =~ /closed=.*?error=/
		expect(finishable.inspect).to be =~ /Protocol::HTTP::Body::Buffered/
	end
end
