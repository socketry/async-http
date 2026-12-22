# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2025-2026, by Samuel Williams.

require "async/http/protocol/http"
require "async/http/a_protocol"

describe Async::HTTP::Protocol::HTTP1 do
	with ".new" do
		it "can configure the protocol" do
			protocol = subject.new(
				persistent: false,
				maximum_line_length: 4096,
			)
			
			expect(protocol.options).to have_keys(
				persistent: be == false,
				maximum_line_length: be == 4096,
			)
		end
		
		it "has the same names as the protocol" do
			expect(subject.new.names).to be == subject.names
		end
		
		with "a configured protocol" do
			include Sus::Fixtures::Async::HTTP::ServerContext
			
			let(:protocol) {subject.new(persistent: false)}
			
			it "applies the options to client and server connections" do
				response = client.get("/")
				
				expect(response.read).to be == "Hello World!"
				expect(response.headers["connection"]).to be == ["close"]
				expect(response.connection).not.to be(:persistent)
			end
		end
	end
	
	it "supports bidirectional streaming" do
		expect(subject).to be(:bidirectional?)
	end
	
	it "supports trailers" do
		expect(subject).to be(:trailer?)
	end
	
	it "supports HTTP/1.1 and HTTP/1.0" do
		expect(subject.names).to be == ["http/1.1", "http/1.0"]
	end
end
