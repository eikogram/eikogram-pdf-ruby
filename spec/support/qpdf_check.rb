# frozen_string_literal: true

require "digest"
require "fileutils"
require "net/http"
require "open3"
require "tempfile"

# Run the same qpdf CLI in WebAssembly when a local checkout lacks qpdf.
module QpdfCheck
  URL = "https://cdn.jsdelivr.net/npm/qpdf-wasm-esm-embedded@1.1.1/qpdf.mjs"
  SHA256 = "68e0beb59e25e5bba25ca8af498225f5095b630e33e05e3196b9374d73f3c462"
  CACHE = File.expand_path("../../tmp/scratch/qpdf-#{SHA256}.mjs", __dir__)
  CHECK = <<~JS
    const fs = require("node:fs");
    const { pathToFileURL } = require("node:url");
    import(pathToFileURL(process.argv[1])).then(async ({ default: QPDF }) => {
      const pdf = await QPDF();
      pdf.FS.writeFile("page.pdf", fs.readFileSync(process.argv[3]));
      process.exitCode = pdf.callMain([process.argv[2], "page.pdf"]);
    });
  JS

  module_function

  def wasm(option, pdf)
    Open3.capture2e("node", "-e", CHECK, wasm_module, option, pdf)
  rescue Errno::ENOENT
    raise "Install qpdf or Node.js to run qpdf --check"
  end

  def wasm_module
    return CACHE if File.file?(CACHE) && Digest::SHA256.file(CACHE).hexdigest == SHA256

    response = Net::HTTP.get_response(URI(URL))
    response.value
    data = response.body
    raise "Unexpected qpdf WebAssembly checksum" unless Digest::SHA256.hexdigest(data) == SHA256

    dir = File.dirname(CACHE)
    FileUtils.mkdir_p(dir)
    Tempfile.create("qpdf", dir, binmode: true) do |file|
      file.write(data)
      file.close
      File.rename(file.path, CACHE)
    end
    CACHE
  end
end
