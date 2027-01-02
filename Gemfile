# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "pry", "~> 0.14"
gem "rake", "~> 13.0"
gem "rspec", "~> 3.13"
gem "rubocop", "~> 1.75"
gem "rubocop-performance", "~> 1.23"
gem "rubocop-rake", "~> 0.7"
gem "rubocop-rspec", "~> 3.5"

gem "chunky_png", "~> 1.4", require: false, group: :test
gem "eikogram-cgm", require: false
gem "eikogram-emf", require: false
gem "eikogram-ps", require: false
gem "json_schemer", "~> 2.0", require: false, group: :test
gem "lens_core", github: "claricle/lens_core", branch: "main", require: false
gem "lutaml", "~> 0.12.0" # the renamed lutaml-model (lutaml/lutaml v0.12.x)
# The corpus has no gemspec. Bundler needs a version to expose the checkout.
gem "pdf-testsuite", "0.0.0", github: "claricle/pdf-testsuite",
                              ref: "50da5eb41099ee401837f980d0fcc177a3cc90ae", require: false, group: :test
gem "simplecov", require: false, group: :test
