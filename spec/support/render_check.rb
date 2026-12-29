# frozen_string_literal: true

require "fileutils"
require_relative "render_fixtures"

module RenderCheck
  module_function

  # Allow rounding in colour conversion and compositing, in 8-bit samples.
  TOLERANCE = 4
  HIGHLIGHT = ChunkyPNG::Color.rgb(255, 0, 255)
  OUTPUT = "tmp/render"
  REFERENCES = "spec/fixtures/render"

  def run
    tool = ENV.fetch("MUTOOL_BIN", "mutool")
    available = system(tool, "-v")
    if available.nil? && !ENV["CI"] && !ENV["MUTOOL_BIN"]
      warn "Skipping render:check (mutool not found on PATH)"
      return
    end
    abort "Cannot run #{tool} -v" unless available

    FileUtils.mkdir_p(OUTPUT)
    failures = RenderFixtures.documents.filter_map do |name, doc|
      render(tool, name, doc)
      name unless matches_reference?(name)
    end
    abort "Render mismatch: #{failures.join(', ')}" unless failures.empty?
  end

  def render(tool, name, doc)
    abort "#{name}: expected a single page" unless doc.pages.count == 1

    pdf = "#{OUTPUT}/#{name}.pdf"
    png = "#{OUTPUT}/#{name}.png"
    FileUtils.rm_f([png, "#{OUTPUT}/#{name}.diff.png"])
    doc.write(pdf)
    # One point per pixel, no ICC transforms or antialiasing, as in viewer_correctness_spec.
    system(tool, "draw", "-q", "-N", "-A", "0", "-r", "72", "-c", "rgb",
           "-o", png, pdf, exception: true)
  end

  def matches_reference?(name)
    reference = ChunkyPNG::Image.from_file("#{REFERENCES}/#{name}.png")
    actual = ChunkyPNG::Image.from_file("#{OUTPUT}/#{name}.png")
    path = "#{OUTPUT}/#{name}.diff.png"
    changed = compare(reference, actual, path)
    warn "#{name}: #{changed} differing pixels#{" — #{path}" if changed.positive?}"
    changed.zero?
  end

  def compare(reference, actual, path)
    width = [reference.width, actual.width].max
    height = [reference.height, actual.height].max
    diff = ChunkyPNG::Image.new(width, height)
    changed = 0
    height.times do |y|
      width.times do |x|
        if matches?(reference, actual, x, y)
          diff[x, y] = actual[x, y]
        else
          changed += 1
          diff[x, y] = HIGHLIGHT
        end
      end
    end
    diff.save(path) if changed.positive?
    changed
  end

  def matches?(reference, actual, x, y)
    return false unless reference.include_xy?(x, y) && actual.include_xy?(x, y)

    ChunkyPNG::Color.euclidean_distance_rgba(reference[x, y], actual[x, y]) <= TOLERANCE
  end
end
