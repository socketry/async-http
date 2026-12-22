# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2021-2026, by Samuel Williams.

require "async/http/internet/instance"
require "sus/fixtures/async/http"

describe Async::HTTP::Internet do
	describe ".instance" do
		it "returns an internet instance" do
			expect(Async::HTTP::Internet.instance).to be_a(Async::HTTP::Internet)
		end
	end
	
	with "a local server" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		
		after do
			Async::HTTP::Internet.instance.close
		end
		
		it "can make requests using the shared instance" do
			response = Async::HTTP::Internet.get(bound_url)
			
			expect(response.read).to be == "Hello World!"
			expect(Async::HTTP::Internet.instance.clients).not.to be(:empty?)
		end
	end
end
