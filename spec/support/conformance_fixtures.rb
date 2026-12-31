# frozen_string_literal: true

require "stringio"

# Builds real PDF fixture documents (through the gem's own Document model
# and Writer) for the PDF/A Unicode and PDF/A-4 levels, PDF/UA-2 and
# WTPDF 1.0 conformance specs and the veraPDF parity harness. No doubles:
# every fixture is a real Eikogram::Pdf::Document serialized to bytes.
module PdfConformanceFixtures
  PDF2_NAMESPACE = "http://iso.org/pdf2/ssn"
  PDFAID_NS = "http://www.aiim.org/pdfa/ns/id/"
  PDFUAID_NS = "http://www.aiim.org/pdfua/ns/id/"
  PDFD_NAMESPACE = "http://pdfa.org/declarations/"
  WTPDF_ACCESSIBILITY_URI =
    "http://pdfa.org/declarations/wtpdf#accessibility1.0"
  WTPDF_REUSE_URI = "http://pdfa.org/declarations/wtpdf#reuse1.0"

  module_function

  # Serialize a document through the gem's writer.
  def bytes(document)
    io = StringIO.new
    document.write(io: io)
    io.string
  end

  def write(document, path)
    File.binwrite(path, bytes(document))
    path
  end

  def minimal_document
    Eikogram::Pdf::Document.new.tap { |doc| doc.pages.add }
  end

  # PDF/A-1b fixture: PDF 1.4 header with the PDF/A-1 identification.
  # No OutputIntent or font program is needed for an empty page.
  def pdfa1_document
    doc = Eikogram::Pdf::Document.new
    doc.version = "1.4"
    doc.pages.add
    add_xmp_stream(doc, xmp_packet(
                          title: "PDF/A-1b fixture",
                          namespaces: ["xmlns:pdfaid=\"#{PDFAID_NS}\""],
                          properties: [
                            "<pdfaid:part>1</pdfaid:part>",
                            "<pdfaid:conformance>B</pdfaid:conformance>",
                          ],
                        ))
    doc.metadata.title = "PDF/A-1b fixture"
    doc
  end

  # PDF/A-2/3 fixture with the gem's PDF/A identification (part 2 or 3 and
  # the given conformance level). The page carries no content, so no font
  # program is needed.
  def pdfa_document(part:, conformance:)
    doc = Eikogram::Pdf::Document.new
    doc.enable_pdf_a!(part: part, conformance: conformance)
    doc.pages.add
    doc
  end

  # PDF/A-4/4e/4f fixture: PDF 2.0 header, sRGB OutputIntent and an XMP
  # identification with pdfaid:rev 2020 (conformance E/F for 4e/4f, absent
  # for base PDF/A-4). +embedded+ adds an EmbeddedFiles name tree, a
  # FileSpec and an EmbeddedFile stream for PDF/A-4f.
  def pdfa4_document(conformance: nil, embedded: false)
    doc = Eikogram::Pdf::Document.new
    doc.version = "2.0"
    doc.pages.add
    icc_bytes = Eikogram::Pdf::Color::DefaultProfile.srgb_bytes
    doc.output_intents.embed_icc(
      icc_bytes, identifier: "sRGB IEC61966-2.1",
                 condition: "sRGB IEC61966-2.1",
                 registry: "http://www.color.org", subtype: :GTS_PDFA1,
    )
    properties = ["<pdfaid:part>4</pdfaid:part>"]
    if conformance
      properties << "<pdfaid:conformance>#{conformance}</pdfaid:conformance>"
    end
    properties << "<pdfaid:rev>2020</pdfaid:rev>"
    add_xmp_stream(doc, xmp_packet(
                          title: "PDF/A-4 fixture",
                          namespaces: ["xmlns:pdfaid=\"#{PDFAID_NS}\""],
                          properties: properties,
                        ))
    add_embedded_file(doc) if embedded
    doc
  end

  # Adds an EmbeddedFiles name tree referencing a FileSpec and an
  # EmbeddedFile stream.
  def add_embedded_file(doc, name: "sample.pdf",
                        payload: "%PDF-1.4\n%embedded\n")
    stream = doc.add({ Type: :EmbeddedFile, Subtype: :"application/pdf" },
                     type: Eikogram::Pdf::Model::Cos::Stream)
    stream.stream = payload
    filespec = doc.add(
      {
        Type: :Filespec, F: name, UF: name, AFRelationship: :Supplement,
        EF: { F: stream.ref, UF: stream.ref }
      },
      type: Eikogram::Pdf::Model::Cos::Dictionary,
    )
    names = doc.add(
      { EmbeddedFiles: { Names: [name, filespec.ref] } },
      type: Eikogram::Pdf::Model::Cos::Dictionary,
    )
    doc.catalog.value[:Names] = names.ref
    stream
  end

  # A tagged PDF fixture with a Document root in the PDF 2.0 namespace and
  # a single child element. +xmp+ carries the profile declaration.
  def accessibility_document(xmp:, display_title: true, version: "2.0",
                             element: :P, element_alt: nil,
                             language: "en-US", parent_namespace: true)
    doc = Eikogram::Pdf::Document.new
    doc.version = version
    doc.pages.add
    doc.catalog.value[:Lang] = language if language
    doc.structure.enable!
    document_element = doc.structure.add_element(:Document)
    if parent_namespace
      ns = doc.add({ Type: :Namespace, NS: PDF2_NAMESPACE },
                   type: Eikogram::Pdf::Model::Cos::Dictionary)
      document_element.value[:NS] = ns.ref
    end
    child = doc.structure.add_child(document_element, element)
    child.value[:Alt] = element_alt if element_alt
    if display_title
      prefs = doc.add({ DisplayDocTitle: true },
                      type: Eikogram::Pdf::Model::Cos::Dictionary)
      doc.catalog.value[:ViewerPreferences] = prefs.ref
    end
    add_xmp_stream(doc, xmp)
    doc
  end

  # PDF/UA-1 fixture: PDF 1.7, pdfuaid:part 1.
  def ua1_document(**)
    xmp = xmp_packet(
      title: "PDF/UA-1 fixture",
      namespaces: ["xmlns:pdfuaid=\"#{PDFUAID_NS}\""],
      properties: ["<pdfuaid:part>1</pdfuaid:part>"],
    )
    accessibility_document(xmp: xmp, version: "1.7",
                           parent_namespace: false, **)
  end

  # PDF/UA-2 fixture: pdfuaid:part 2, pdfuaid:rev 2024.
  def ua2_document(**)
    xmp = xmp_packet(
      title: "PDF/UA-2 fixture",
      namespaces: ["xmlns:pdfuaid=\"#{PDFUAID_NS}\""],
      properties: [
        "<pdfuaid:part>2</pdfuaid:part>",
        "<pdfuaid:rev>2024</pdfuaid:rev>",
      ],
    )
    accessibility_document(xmp: xmp, **)
  end

  # WTPDF 1.0 fixture: the conformance-level declaration URI
  # (accessibility1.0 for wt1a, reuse1.0 for wt1r) in the PDF
  # declarations extension schema (pdfd:declarations -> pdfd:conformsTo).
  def wtpdf_document(level: :wt1a, **)
    uri = level == :wt1r ? WTPDF_REUSE_URI : WTPDF_ACCESSIBILITY_URI
    declarations = <<~XML
      <pdfd:declarations>
        <rdf:Bag>
          <rdf:li rdf:parseType="Resource">
            <pdfd:conformsTo>#{uri}</pdfd:conformsTo>
          </rdf:li>
        </rdf:Bag>
      </pdfd:declarations>
    XML
    xmp = xmp_packet(
      title: "WTPDF fixture",
      namespaces: ["xmlns:pdfd=\"#{PDFD_NAMESPACE}\""],
      properties: [declarations],
    )
    accessibility_document(xmp: xmp, **)
  end

  def add_xmp_stream(doc, xmp)
    stream = doc.add({ Type: :Metadata, Subtype: :XML },
                     type: Eikogram::Pdf::Model::Cos::Stream)
    stream.stream = xmp
    doc.catalog.value[:Metadata] = stream.ref
    stream
  end

  def xmp_packet(title:, namespaces: [], properties: [])
    <<~XMP
      <?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>
      <x:xmpmeta xmlns:x="adobe:ns:meta/">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
          xmlns:dc="http://purl.org/dc/elements/1.1/"
          #{namespaces.join("\n    ")}
      >
        <dc:title><rdf:Alt><rdf:li xml:lang="x-default">#{title}</rdf:li></rdf:Alt></dc:title>
        #{properties.join("\n  ")}
      </rdf:Description>
      </rdf:RDF>
      </x:xmpmeta>
      <?xpacket end="w"?>
    XMP
  end
end
