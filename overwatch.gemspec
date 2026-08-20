# frozen_string_literal: true

require_relative "lib/overwatch/version"

Gem::Specification.new do |spec|
  spec.name = "ai-overwatch"
  spec.version = Overwatch::VERSION
  spec.authors = ["phurley"]
  spec.summary = "A small Ruby DSL for orchestrating AI agents"
  spec.homepage = "https://github.com/phurley/ai-overwatch"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1.0"

  spec.files = Dir.chdir(__dir__) { `git ls-files -z`.split("\0") }
  spec.bindir = "exe"
  spec.executables = ["overwatch"]

  spec.add_development_dependency "rspec", "~> 3.13"
  spec.add_development_dependency "rake", "~> 13.2"
end
