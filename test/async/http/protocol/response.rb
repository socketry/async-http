# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/response"

describe Async::HTTP::Protocol::Response do
	let(:response) {subject.new("HTTP/1.1", 200, Protocol::HTTP::Headers.new)}
	
	it "has no connection by default" do
		expect(response.connection).to be_nil
		expect(response).not.to be(:hijack?)
	end
	
	it "has no peer without a connection" do
		expect(response.peer).to be_nil
		expect(response.remote_address).to be_nil
	end
	
	it "can be inspected" do
		expect(response.inspect).to be =~ /status=200/
	end
end
