#!/usr/bin/env ruby
# frozen_string_literal: true

# Measures the shipped PDF conformance profiles from the library itself.
#
# Output is deterministic JSON (no timestamps, sorted keys). The committed
# data/conformance_metrics.json is this script's output; the spec suite fails
# when the committed file and a fresh measurement differ.
#
# Measures, per dispatched profile (profile family and, where the family has
# levels, the level):
#
#   rules         Requirement rules of the profile: the distinct rule ids of
#                 the rule set the profile validates with; for the
#                 structure-elements validator, the distinct rule ids its
#                 shipped source raises.
#   registered    Rules backed by a shipped check: rule-set rules whose check
#                 is callable; structure_elements rule ids raised in its
#                 source.
#   fixtures      Expected-verdict validation fixtures under
#                 spec/fixtures/conform/profiles/<profile>: none shipped, so
#                 null.

require "json"
require_relative "../lib/eikogram/pdf"

module ConformanceMetrics
  ROOT = File.expand_path("..", __dir__).freeze
  SCHEMA = 1
  SOURCE = "https://github.com/eikogram/eikogram-pdf-ruby"
  STRUCTURE_ELEMENTS = File.join(
    ROOT, "lib/eikogram/pdf/conformance/structure_elements.rb"
  ).freeze

  module_function

  def build
    {
      "schema" => SCHEMA,
      "source" => SOURCE,
      "generated_by" => "script/conformance_metrics.rb",
      "definitions" => definitions,
      "profiles" => rows.sort_by { |row| row.fetch("profile") },
    }
  end

  def definitions
    {
      "profile" => "The profile family and, where the family has levels, the level dispatched by Eikogram::Pdf.validate (family/level); a family without levels is named alone.",
      "rules" => "Declared requirement rules of the profile: the distinct rule ids registered in the rule set the profile validates with (structure_elements: the distinct rule ids the shipped validator raises).",
      "registered_percent" => "Percentage of the profile's declared requirement rules backed by a shipped check: every rule in a profile rule set carries a callable check, and every structure_elements rule id is raised by a branch of its validator.",
      "fixture_pass_percent" => "Percentage of the profile's validation fixtures under spec/fixtures/conform/profiles that receive the expected verdict: a valid fixture validates with no errors, an invalid fixture validates with at least one error. Null when the profile ships no fixture corpus.",
    }
  end

  def rows
    Eikogram::Pdf::Conform::Validator::PROFILES.flat_map do |family, spec|
      measure_family(family, spec)
    end
  end

  def measure_family(family, spec)
    mod = Eikogram::Pdf::Conformance.const_get(spec.fetch(:module))
    if mod.respond_to?(:profiles)
      mod.profiles.map do |level, rule_set|
        rule_set_row(family, level, rule_set)
      end
    elsif mod.const_defined?(:RULESET)
      [rule_set_row(family, nil, mod::RULESET)]
    else
      [structure_elements_row(family)]
    end
  end

  def rule_set_row(family, level, rule_set)
    rules = rule_ids(rule_set.rules)
    registered = rule_ids(rule_set.rules.select { |rule| callable?(rule) })
    profile_row(
      profile_name(family, level),
      description(rule_set.name, level),
      citation_uri(rule_set.name),
      rules.size,
      registered.size,
    )
  end

  def structure_elements_row(family)
    rules = structure_elements_rule_ids
    profile_row(
      profile_name(family, nil),
      "Structure elements",
      citation_uri("structure-elements"),
      rules.size,
      rules.size,
    )
  end

  def profile_row(profile, description, specification, rules, registered)
    {
      "profile" => profile,
      "description" => description,
      "specification" => specification,
      "rules" => rules,
      "registered" => registered,
      "registered_percent" => percent(registered, rules),
      "fixtures" => nil,
    }
  end

  def rule_ids(rules)
    rules.map(&:id).uniq
  end

  def callable?(rule)
    rule.check.respond_to?(:call)
  end

  def structure_elements_rule_ids
    File.read(STRUCTURE_ELEMENTS).scan(/rule_id: "([^"]+)"/).flatten.uniq.sort
  end

  def profile_name(family, level)
    level ? "#{family}/#{level}" : family.to_s
  end

  def description(name, level)
    level ? "#{name} (#{level})" : name
  end

  def citation_uri(rule_set_name)
    Eikogram::Pdf::Conform::LensCitations.profile(rule_set_name).first.uri
  end

  def percent(part, whole)
    return 0.0 if whole.zero?

    (100.0 * part / whole).round(1)
  end

  def canonical(value)
    case value
    when Hash then value.keys.sort.to_h { |key| [key, canonical(value[key])] }
    when Array then value.map { |item| canonical(item) }
    else value
    end
  end

  def json
    @json ||= "#{JSON.pretty_generate(canonical(build))}\n"
  end
end

if $PROGRAM_NAME == __FILE__
  File.write(ARGV.fetch(0), ConformanceMetrics.json) if ARGV[0]
  puts ConformanceMetrics.json unless ARGV[0]
end
