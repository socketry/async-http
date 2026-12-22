# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2018-2026, by Samuel Williams.
# Copyright, 2024, by Igor Sidorov.
# Copyright, 2024, by Hal Brodigan.

require "async/http/internet"
require "async/reactor"

require "json"
require "sus/fixtures/async"
require "sus/fixtures/async/http"
require "sus/fixtures/openssl"

describe Async::HTTP::Internet do
	include Sus::Fixtures::Async::ReactorContext
	
	let(:internet) {subject.new}
	let(:headers) {[["accept", "*/*"], ["user-agent", "async-http"]]}
	
	it "can fetch remote website" do
		response = internet.get("https://www.google.com/", headers)
		
		expect(response).to be(:success?)
		
		response.close
	end
	
	it "can accept URI::HTTP objects" do
		uri = URI.parse("https://www.google.com/")
		response = internet.get(uri, headers)
		
		expect(response).to be(:success?)
	ensure
		response&.close
	end
	
	let(:sample) {{"hello" => "world"}}
	let(:body) {[JSON.dump(sample)]}
	
	with "a local server" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		
		after do
			internet.close
		end
		
		it "closes the response after the block" do
			response = nil
			
			result = internet.get(bound_url) do |block_response|
				response = block_response
				response.read
			end
			
			expect(result).to be == "Hello World!"
			expect(response.body).to be_nil
		end
		
		it "closes all clients" do
			internet.get(bound_url).read
			
			clients = internet.clients.values
			expect(clients.size).to be == 1
			
			internet.close
			
			expect(internet.clients).to be(:empty?)
			expect(clients.first.delegate.pool).to be(:empty?)
		end
	end
	
	with "a server with an expired certificate" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		include Sus::Fixtures::OpenSSL::InvalidCertificateContext
		
		let(:url) {"https://localhost:0"}
		
		let(:server_context) do
			OpenSSL::SSL::SSLContext.new.tap do |context|
				context.cert = certificate
				context.key = key
			end
		end
		
		def endpoint_options
			super.merge(ssl_context: server_context)
		end
		
		it "can fetch from a custom endpoint whose SSL context accepts the certificate" do
			ssl_context = OpenSSL::SSL::SSLContext.new
			ssl_context.set_params(verify_mode: OpenSSL::SSL::VERIFY_NONE)
			
			endpoint = Async::HTTP::Endpoint.parse(bound_url, ssl_context: ssl_context)
			
			response = internet.get(endpoint, headers)
			
			expect(response).to be(:success?)
			expect(response.read).to be == "Hello World!"
		ensure
			response&.close
		end
		
		it "rejects the certificate with the default SSL context" do
			expect do
				internet.get(bound_url, headers)
			end.to raise_exception(OpenSSL::SSL::SSLError, message: be =~ /certificate verify failed/)
		end
	end
end
