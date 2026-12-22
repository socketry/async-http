# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2017-2026, by Samuel Williams.

require "async/http/server"
require "async/http/client"
require "async/reactor"

require "async/http/endpoint"
require "protocol/http/accept_encoding"

require "sus/fixtures/async"
require "sus/fixtures/async/http"

describe Async::HTTP::Client do
	with "basic server" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		
		it "client can get resource" do
			response = client.get("/")
			response.read
			expect(response).to be(:success?)
		end
		
		with "client" do
			with "#as_json" do
				it "generates a JSON representation" do
					expect(client.as_json).to be == {
						endpoint: client.endpoint.to_s,
						protocol: client.protocol,
						retries: client.retries,
						scheme: endpoint.scheme,
						authority: endpoint.authority,
					}
				end
				
				it "generates a JSON string" do
					expect(JSON.dump(client)).to be == client.to_json
				end
			end
		end
		
		with "server" do
			with "#as_json" do
				it "generates a JSON representation" do
					expect(server.as_json).to be == {
						endpoint: server.endpoint.to_s,
						protocol: server.protocol,
						scheme: server.scheme,
					}
				end
				
				it "generates a JSON string" do
					expect(JSON.dump(server)).to be == server.to_json
				end
			end
		end
	end
	
	with ".open" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		
		it "closes the client after the block" do
			opened_client = nil
			
			result = Async::HTTP::Client.open(client_endpoint) do |client|
				opened_client = client
				client.get("/").read
			end
			
			expect(result).to be == "Hello World!"
			expect(opened_client.pool).to be(:empty?)
		end
		
		it "returns the client without a block" do
			opened_client = Async::HTTP::Client.open(client_endpoint)
			
			expect(opened_client).to be_a(Async::HTTP::Client)
			expect(opened_client.get("/").read).to be == "Hello World!"
		ensure
			opened_client&.close
		end
	end
	
	with "#secure?" do
		include Sus::Fixtures::Async::ReactorContext
		
		it "is secure for https endpoints" do
			client = Async::HTTP::Client.new(Async::HTTP::Endpoint.parse("https://localhost"))
			expect(client).to be(:secure?)
		ensure
			client&.close
		end
		
		it "is not secure for http endpoints" do
			client = Async::HTTP::Client.new(Async::HTTP::Endpoint.parse("http://localhost"))
			expect(client).not.to be(:secure?)
		ensure
			client&.close
		end
	end
	
	with "connection_limit:" do
		include Sus::Fixtures::Async::ReactorContext
		
		it "is deprecated in favour of limit:" do
			warnings = []
			
			mock(Warning) do |mock|
				mock.replace(:warn) do |message, **options|
					warnings << message
				end
			end
			
			client = Async::HTTP::Client.new(Async::HTTP::Endpoint.parse("http://localhost"), connection_limit: 2)
			
			expect(client.pool.limit).to be == 2
			expect(warnings).to have_value(be =~ /connection_limit: option is deprecated/)
		ensure
			client&.close
		end
	end
	
	with "non-existant host" do
		include Sus::Fixtures::Async::ReactorContext
		
		let(:endpoint) {Async::HTTP::Endpoint.parse("http://the.future")}
		let(:client) {Async::HTTP::Client.new(endpoint)}
		
		it "should fail to connect" do
			expect do
				client.get("/")
			end.to raise_exception(SocketError, message: be =~ /not known/)
		end
	end
end
