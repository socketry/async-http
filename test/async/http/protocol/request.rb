# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/request"

describe Async::HTTP::Protocol::Request do
	let(:request) {subject.new("http", "localhost", "GET", "/", "HTTP/1.1", Protocol::HTTP::Headers.new)}
	
	it "has no connection by default" do
		expect(request.connection).to be_nil
		expect(request).not.to be(:hijack?)
	end
	
	it "has no peer without a connection" do
		expect(request.peer).to be_nil
		expect(request.remote_address).to be_nil
	end
	
	it "ignores interim responses" do
		expect(request.write_interim_response(100)).to be_nil
	end
	
	it "can be inspected" do
		expect(request.inspect).to be =~ /method=GET path=\/ version=HTTP\/1.1/
	end
end
