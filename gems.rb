# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2017-2026, by Samuel Williams.

source "https://rubygems.org"

gemspec

# gem "async", path: "../async"
# gem "io-endpoint", path: "../io-endpoint"
# gem "io-stream", path: "../io-stream"
# gem "openssl", git: "https://github.com/ruby/openssl.git"
# gem "traces", path: "../traces"
# gem "sus-fixtures-async-http", path: "../sus-fixtures-async-http"

# gem "protocol-http", path: "../protocol-http"
# gem "protocol-http1", path: "../protocol-http1"

# Temporary, until a release of protocol-http1 includes `Protocol::HTTP1::Connection#write_error` (drop this commit before merging):
gem "protocol-http1", git: "https://github.com/socketry/protocol-http1", branch: "early-response"

# gem "protocol-http2", path: "../protocol-http2"
# gem "protocol-hpack", path: "../protocol-hpack"

group :maintenance, optional: true do
	gem "bake-modernize"
	gem "bake-gem-github", "~> 0.7.0"
	gem "bake-releases"
	
	gem "agent-context"
	
	gem "utopia-project"
end

group :test do
	gem "sus"
	gem "covered"
	
	gem "rubocop"
	gem "rubocop-md"
	gem "rubocop-socketry"
	gem "metrics", "~> 0.12"
	gem "traces", "~> 0.10"
	
	gem "sus-fixtures-async"
	gem "sus-fixtures-async-http", "~> 0.8"
	gem "sus-fixtures-console"
	gem "sus-fixtures-openssl"
	gem "sus-fixtures-benchmark"
	
	gem "bake-test"
	gem "bake-test-external"
	
	gem "async-container", "~> 0.14"
	
	gem "localhost"
	gem "rack-test"
end
