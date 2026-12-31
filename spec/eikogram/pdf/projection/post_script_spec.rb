# frozen_string_literal: true

require "spec_helper"

RSpec.describe Eikogram::Pdf::Projection::PostScript do
  let(:projection) { described_class.new(Eikogram::Ps.parse(source)) }
  let(:bytes) { write(projection) }
  let(:page) { Eikogram::Pdf.parse(bytes).pages.first }
  let(:content) { page.decoded_content }

  def write(adapter)
    io = StringIO.new("".b)
    adapter.document.write(io: io)
    io.string
  end

  shared_examples "a single-page projection" do |bounds|
    it "writes a deterministic, Lens-valid PDF" do
      expect(projection.warnings).to be_empty
      expect(bytes).to eq(write(described_class.new(Eikogram::Ps.parse(source))))
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
      expect(page.document.pages.count).to eq(1)
    end

    it "keeps the BoundingBox and PostScript's upward axis" do
      expect(page).to have_attributes(media_box: bounds, trim_box: bounds)
      expect(content).not_to include(" cm\n")
    end
  end

  context "with a PS page and a deferred BoundingBox" do
    let(:source) { read_fixture("projection", "ps", "outline.ps") }

    it_behaves_like "a single-page projection", [5, 15, 65, 70]

    it "fills in RGB and restores both the path and CMYK stroke" do
      path = <<~PATH
        10 20 m
        50 20 l
        60 30 60 50 50 60 c
        10 60 l
        h
      PATH
      expect(content).to include(<<~CONTENT)
        0 0.25 1 0 k
        0 0.25 1 0 K
        2 w
        q
        0.5 0 1 rg
        0.5 0 1 RG
        #{path}f
        Q
        #{path}S
      CONTENT
    end
  end

  context "with an EPS label" do
    let(:source) { read_fixture("projection", "ps", "label.eps") }

    it_behaves_like "a single-page projection", [-12, -5, 108, 45]

    it "clips the background to a curved outline" do
      expect(content).to include(<<~CONTENT)
        q
        -10 0 m
        0 40 90 40 100 0 c
        h
        W
        n
        0 0.5 1 rg
        0 0.5 1 RG
        -10 0 110 40 re
        f
      CONTENT
    end

    it "uses the selected font and advances the current point between shows" do
      expect(content).to include(<<~CONTENT)
        0 0 0 1 k
        0 0 0 1 K
        BT
        1 0 0 1 12 10 Tm
        /F1 10 Tf
        (PS) Tj
        ET
        BT
        1 0 0 1 24 10 Tm
        /F1 10 Tf
        (!) Tj
        ET
        Q
      CONTENT
    end
  end

  it "accepts a program built directly from typed operators without literal nodes" do
    operators = Eikogram::Ps::Model::Operators
    body = [
      operators::Path::Moveto.new(x: 12, y: 8),
      operators::Path::Lineto.new(x: 20, y: 30),
      operators::Painting::Stroke.new,
    ]
    program = Eikogram::Ps::Model::Program.new(body: body)
    adapter = described_class.new(program)
    expect(adapter.document.pages.first.decoded_content).to eq("12 8 m\n20 30 l\nS\n")
    expect(adapter.warnings).to be_empty
  end

  context "with a translated EPS square" do
    let(:source) do
      <<~PS
        %!PS-Adobe-3.0 EPSF-3.0
        %%BoundingBox: 0 0 100 100
        %%EndComments
        gsave 50 50 translate 1 0 0 setrgbcolor 0 0 20 20 rectfill grestore
        0 0 5 5 rectstroke
      PS
    end

    it "moves the square to 50..70 and restores the original coordinates" do
      expect(content).to eq(<<~CONTENT)
        q
        1 0 0 1 50 50 cm
        1 0 0 rg
        1 0 0 RG
        0 0 20 20 re
        f
        Q
        0 0 5 5 re
        S
      CONTENT
      expect(projection.warnings).to be_empty
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
    end
  end

  context "with save and restore around a translation" do
    let(:source) { "save 50 50 translate 0 0 20 20 rectfill restore 0 0 10 10 rectfill" }

    it "restores the page coordinates before painting the second square" do
      expect(content).to eq(<<~CONTENT)
        q
        1 0 0 1 50 50 cm
        0 0 20 20 re
        f
        Q
        0 0 10 10 re
        f
      CONTENT
      expect(projection.warnings).to be_empty
    end
  end

  context "with unsupported operators above a save object" do
    {
      "initclip" => %w[initclip],
      "erasepage" => %w[erasepage],
      "myproc" => %w[myproc],
      "false setpacking" => %w[false setpacking],
      "currentpacking" => %w[currentpacking],
      "false setglobal" => %w[false setglobal],
      "countdictstack" => %w[countdictstack],
      "mark 10 cleartomark" => %w[mark cleartomark],
      "(label) false charpath" => %w[false charpath],
      "0 0 moveto currentpoint pop pop" => %w[currentpoint pop pop],
      "(label) stringwidth pop pop" => %w[stringwidth pop pop],
      "<< /PageSize [100 100] >> setpagedevice" => %w[setpagedevice],
    }.each do |operators, warnings|
      it "restores the coordinates after #{operators}" do
        source = "save 50 50 translate #{operators} restore 0 0 10 10 rectfill"
        adapter = described_class.new(Eikogram::Ps.parse(source))
        expect(adapter.document.pages.first.decoded_content).to eq("q\n1 0 0 1 50 50 cm\nQ\n0 0 10 10 re\nf\n")
        expect(adapter.warnings.map(&:operator)).to eq(warnings)
      end
    end

    let(:source) do
      "save 50 50 translate 1 setflat 0 0 20 20 rectfill restore 0 0 10 10 rectfill"
    end

    it "consumes the flatness operand and restores before the second square" do
      expect(content).to eq("q\n1 0 0 1 50 50 cm\n0 0 20 20 re\nf\nQ\n0 0 10 10 re\nf\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[setflat])
    end

    context "with a colour setter whose model omits its input count" do
      let(:source) { "save 2 2 scale 1 0 0 sethsbcolor restore 0 0 10 10 rectfill" }

      it "consumes all three colour components above the save" do
        expect(content).to eq("q\n2 0 0 2 0 0 cm\nQ\n0 0 10 10 re\nf\n")
        expect(projection.warnings.map(&:operator)).to eq(%w[sethsbcolor])
      end
    end

    context "with a dictionary scope" do
      let(:source) { "save 2 2 scale 1 dict begin end restore 0 0 10 10 rectfill" }

      it "keeps the save underneath the dictionary" do
        expect(content).to eq("q\n2 0 0 2 0 0 cm\nQ\n0 0 10 10 re\nf\n")
        expect(projection.warnings.map(&:operator)).to eq(%w[dict begin end])
      end
    end
  end

  context "with an unsupported setter above a saved matrix" do
    let(:source) { "matrix currentmatrix 50 50 translate true setoverprint setmatrix 0 0 1 1 rectfill" }

    it "consumes the boolean and leaves the matrix available to setmatrix" do
      expect(content).to eq("1 0 0 1 50 50 cm\n1 0 0 1 -50 -50 cm\n0 0 1 1 re\nf\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[true setoverprint])
    end
  end

  context "when grestore reaches a save boundary" do
    let(:source) { "save 50 50 translate grestore 3 3 translate restore 0 0 1 1 rectfill" }

    it "returns to the saved coordinates and keeps the save available for restore" do
      expect(content).to eq(<<~CONTENT)
        q
        1 0 0 1 50 50 cm
        Q
        q
        1 0 0 1 3 3 cm
        Q
        0 0 1 1 re
        f
      CONTENT
      expect(projection.warnings).to be_empty
    end
  end

  context "with a matrix saved on the operand stack" do
    let(:source) do
      "matrix currentmatrix 50 50 translate 0 0 20 20 rectfill setmatrix 0 0 10 10 rectfill"
    end

    it "undoes the translation before painting the second square" do
      expect(content).to eq(<<~CONTENT)
        1 0 0 1 50 50 cm
        0 0 20 20 re
        f
        1 0 0 1 -50 -50 cm
        0 0 10 10 re
        f
      CONTENT
      expect(projection.warnings).to be_empty
    end
  end

  context "with a named currentmatrix destination" do
    let(:source) do
      <<~PS
        /m matrix def
        gsave 50 50 translate m currentmatrix pop grestore
        m concat 0 0 20 20 rectfill
      PS
    end

    it "retains the captured translation for concat after the result is popped" do
      expect(content).to eq(<<~CONTENT)
        q
        1 0 0 1 50 50 cm
        Q
        1 0 0 1 50 50 cm
        0 0 20 20 re
        f
      CONTENT
    end

    context "when a literal destination has multiple names" do
      let(:source) do
        <<~PS
          /m [1 0 0 1 80 90] def /alias m def
          /captured m currentmatrix def
          2 3 scale /again captured currentmatrix def
          5 7 translate alias setmatrix 0 0 10 10 rectfill
        PS
      end

      it "writes through the returned destination so setmatrix sees the update through an alias" do
        expect(content).to eq("2 0 0 3 0 0 cm\n1 0 0 1 5 7 cm\n1 0 0 1 -5 -7 cm\n0 0 10 10 re\nf\n")
        expect(projection.warnings).to be_empty
      end
    end

    context "with two initially equal destinations across save and restore" do
      let(:source) do
        <<~PS
          /a matrix def /b matrix def
          save 5 7 translate /captured a currentmatrix def
          a concat b concat restore
          a concat 0 0 10 10 rectfill
        PS
      end

      it "updates only the destination and rolls back the write on restore" do
        expect(content).to eq(<<~CONTENT)
          q
          1 0 0 1 5 7 cm
          1 0 0 1 5 7 cm
          1 0 0 1 0 0 cm
          Q
          1 0 0 1 0 0 cm
          0 0 10 10 re
          f
        CONTENT
        expect(projection.warnings).to be_empty
      end
    end
  end

  context "with an unknown operator above a saved matrix" do
    let(:source) { "matrix currentmatrix 50 50 translate initclip setmatrix 0 0 10 10 rectfill" }

    it "resets the matrix before painting and still reports the unknown operator" do
      expect(content).to eq("1 0 0 1 50 50 cm\n1 0 0 1 -50 -50 cm\n0 0 10 10 re\nf\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[initclip])
    end
  end

  context "with a discarded save object" do
    let(:source) { "save 2 2 scale pop initclip restore 0 0 10 10 rectfill" }

    it "does not restore a save that is no longer on the operand stack" do
      expect(content).to eq("q\n2 0 0 2 0 0 cm\n0 0 10 10 re\nf\nQ\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[pop initclip restore])
    end
  end

  context "with a saved matrix above a save object" do
    let(:source) do
      "save 2 2 scale matrix currentmatrix 5 6 translate initclip restore setmatrix " \
        "0 0 10 10 rectfill restore 0 0 10 10 rectfill"
    end

    it "keeps the matrix for setmatrix when the first restore cannot reach the save" do
      expect(content).to eq(<<~CONTENT)
        q
        2 0 0 2 0 0 cm
        1 0 0 1 5 6 cm
        1 0 0 1 -5 -6 cm
        0 0 10 10 re
        f
        Q
        0 0 10 10 re
        f
      CONTENT
      expect(projection.warnings.map(&:operator)).to eq(%w[initclip restore])
    end
  end

  context "with named saves and nested graphics states" do
    let(:source) do
      <<~PS
        2 3 scale /original matrix currentmatrix def
        /saved save def 5 7 translate gsave 2 2 scale saved restore
        10 20 translate 1 setgray original setmatrix 0 0 10 10 rectfill
      PS
    end

    it "unwinds to the matching save and resets only the matrix at setmatrix" do
      expect(content).to eq(<<~CONTENT)
        2 0 0 3 0 0 cm
        q
        1 0 0 1 5 7 cm
        q
        2 0 0 2 0 0 cm
        Q
        Q
        1 0 0 1 10 20 cm
        1 g
        1 G
        1 0 0 1 -10 -20 cm
        0 0 10 10 re
        f
      CONTENT
      expect(projection.warnings).to be_empty
    end
  end

  context "with invalid restoration operands" do
    let(:source) { "gsave 3 4 translate restore [1 2] setmatrix 0 0 10 10 rectfill grestore" }

    it "warns without popping an unrelated graphics state or applying an invalid matrix" do
      expect(content).to eq("q\n1 0 0 1 3 4 cm\n0 0 10 10 re\nf\nQ\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[restore setmatrix])
    end
  end

  context "with a named literal matrix" do
    let(:source) { "/m [1 0 0 1 50 50] def m concat 0 0 20 20 rectfill" }

    it "translates the square to 50..70 without warnings" do
      expect(content).to eq("1 0 0 1 50 50 cm\n0 0 20 20 re\nf\n")
      expect(projection.warnings).to be_empty
    end

    context "when the array has too few entries" do
      let(:source) { "/m [1 0 0 1] def m concat 0 0 20 20 rectfill" }

      it "reports the invalid matrix at concat and leaves the coordinates unchanged" do
        expect(content).to eq("0 0 20 20 re\nf\n")
        expect(projection.warnings.map(&:operator)).to eq(%w[concat])
      end
    end
  end

  context "with successive coordinate transformations" do
    let(:source) do
      <<~PS
        1 1 add 2 scale 90 rotate [1 0.5 -1 1 60 5] concat
        0 0 moveto 20 0 lineto 0 20 lineto closepath fill
      PS
    end

    it "scales, rotates counterclockwise in degrees and concatenates in source order" do
      matrices = content.lines.grep(/ cm$/).map { |line| line.split.take(6).map(&:to_f) }
      expect(matrices.size).to eq(3)
      expect(matrices[0]).to eq([2, 0, 0, 2, 0, 0])
      expect(matrices[1].map { |v| v.round(10) }).to eq([0, 1, -1, 0, 0, 0])
      expect(matrices[2]).to eq([1, 0.5, -1, 1, 60, 5])
      expect(content).to end_with("0 0 m\n20 0 l\n0 20 l\nh\nf\n")
      expect(projection.warnings).to be_empty
    end
  end

  context "with a transform during path construction" do
    let(:source) { "10 20 moveto 5 8 translate 2 3 rlineto stroke" }

    it "keeps the existing point fixed on the page" do
      expect(content).to eq("1 0 0 1 5 8 cm\n5 12 m\n7 15 l\nS\n")
    end
  end

  context "with unresolved transforms" do
    let(:source) { "missing 2 scale [1 2 3] concat 0 0 20 20 rectfill" }

    it "warns and continues without changing the coordinate system" do
      expect(content).to eq("0 0 20 20 re\nf\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[missing scale concat])
    end
  end

  context "with roll before a drawing operator" do
    let(:source) { "20 30 50 60 4 2 roll rectfill" }

    it "swaps the rectangle's origin and dimensions" do
      expect(content).to eq("50 60 20 30 re\nf\n")
      expect(projection.warnings).to be_empty
    end

    context "with translation operands" do
      let(:source) { "50 10 2 1 roll translate 0 0 20 20 rectfill" }

      it "translates the square using the reordered coordinates" do
        expect(content).to eq("1 0 0 1 10 50 cm\n0 0 20 20 re\nf\n")
        expect(projection.warnings).to be_empty
      end
    end

    context "with colour components" do
      let(:source) { "1 0 0 3 1 roll setrgbcolor 0 0 20 20 rectfill" }

      it "rotates the red component into the green position" do
        expect(content).to eq("0 1 0 rg\n0 1 0 RG\n0 0 20 20 re\nf\n")
        expect(projection.warnings).to be_empty
      end
    end

    context "with a computed count and a negative shift" do
      let(:source) { "10 20 30 40 1 2 add -4 roll rectfill" }

      it "rotates only the top three values and wraps the shift" do
        expect(content).to eq("10 30 40 20 re\nf\n")
        expect(projection.warnings).to be_empty
      end
    end

    context "when the count exceeds the available operands" do
      let(:source) { "50 10 3 1 roll translate 0 0 20 20 rectfill" }

      it "warns instead of translating with the original values" do
        expect(content).to eq("0 0 20 20 re\nf\n")
        expect(projection.warnings.map(&:operator)).to eq(%w[roll translate])
      end
    end
  end

  context "with unknown procedure results from forall" do
    let(:source) { "10 20 [50 60] { } forall translate 0 0 20 20 rectfill" }

    it "skips the dependent translation and paints with fresh operands" do
      expect(content).to eq("0 0 20 20 re\nf\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[forall translate])
    end

    context "with a saved state underneath the operands" do
      let(:source) { "save 2 2 scale 10 20 [50 60] { } forall translate restore 0 0 20 20 rectfill" }

      it "prevents the skipped translation from consuming the save" do
        expect(content).to eq("q\n2 0 0 2 0 0 cm\nQ\n0 0 20 20 re\nf\n")
        expect(projection.warnings.map(&:operator)).to eq(%w[forall translate])
      end
    end
  end

  context "with arithmetic operands" do
    let(:source) do
      <<~PS
        0.5 0.5 add 0 0 setrgbcolor
        3 2 div setlinewidth
        10 2 mul 30 moveto 50 50 lineto stroke
        0 0 1 1 add 1 rectfill
      PS
    end

    it "paints with the computed colour, width, coordinates and rectangle dimensions" do
      expect(content).to eq(<<~CONTENT)
        1 0 0 rg
        1 0 0 RG
        1.5 w
        20 30 m
        50 50 l
        S
        0 0 2 1 re
        f
      CONTENT
      expect(projection.warnings).to be_empty
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
    end
  end

  context "with bound path procedures" do
    let(:source) do
      <<~PS
        %!PS-Adobe-3.0 EPSF-3.0
        %%BoundingBox: 0 0 100 100
        %%EndComments
        /m { moveto } bind def /l { lineto } bind def
        /h { closepath } bind def /f { fill } bind def
        newpath 10 10 m 90 10 l 90 90 l h f
      PS
    end

    it_behaves_like "a single-page projection", [0, 0, 100, 100]

    it "consumes the caller's coordinates and fills the triangle" do
      expect(content).to eq("10 10 m\n90 10 l\n90 90 l\nh\nf\n")
    end
  end

  context "with a large path drawn through bound aliases" do
    let(:source) do
      lines = "1 1 l\n" * 100_001
      "/m { moveto } bind def /l { lineto } bind def /S { stroke } bind def 0 0 m\n#{lines}S 10 10 m 20 20 l S"
    end

    it "paints every segment and continues with the second stroke" do
      drawing = projection.document.pages.first.decoded_content
      expect(drawing.scan(" l\n").size).to eq(100_002)
      expect(drawing.scan("S\n").size).to eq(2)
      expect(drawing).to end_with("S\n10 10 m\n20 20 l\nS\n")
      expect(projection.warnings).to be_empty
    end
  end

  context "with Cairo's rectangle procedure" do
    let(:source) do
      <<~PS
        /f { fill } bind def
        /re { exch dup neg 3 1 roll 5 3 roll moveto 0 rlineto
              0 exch rlineto 0 rlineto closepath } bind def
        10 10 20 30 re f
      PS
    end

    it "uses the width and height to draw all four sides" do
      expect(content).to eq("10 10 m\n30 10 l\n30 40 l\n10 40 l\nh\nf\n")
      expect(projection.warnings).to be_empty
    end
  end

  context "with a procedure returning a distance" do
    let(:source) do
      <<~PS
        /inch { 72 mul } def
        /Helvetica findfont 0.5 inch scalefont setfont
        0.25 inch 1 inch moveto (Hi) show
      PS
    end

    it "uses the returned points for the font size and both coordinates" do
      expect(content).to include("1 0 0 1 18 72 Tm\n/F1 36 Tf\n(Hi) Tj")
      expect(projection.warnings).to be_empty
    end
  end

  context "with a Cairo-style prolog and a nested drawing procedure" do
    let(:source) do
      <<~PS
        /q { gsave } bind def /Q { grestore } bind def
        /cm { 6 array astore concat } bind def
        /m { moveto } bind def /l { lineto } bind def
        /c { curveto } bind def /S { stroke } bind def
        /outline { 1 2 m 3 4 l 5 6 7 8 9 10 c S } def
        q 1 0 0 -1 0 721 cm outline Q
        outline
      PS
    end

    it "replays the same path inside and outside the flipped coordinate system" do
      path = "1 2 m\n3 4 l\n5 6 7 8 9 10 c\nS\n"
      expect(content).to eq("q\n1 0 0 -1 0 721 cm\n#{path}Q\n#{path}")
      expect(projection.warnings).to be_empty
    end
  end

  context "with a redefined painting operator" do
    let(:source) { "/fill { stroke } bind def /paint { fill } def 10 10 moveto 90 90 lineto paint" }

    it "looks up the built-in name before painting the line" do
      expect(content).to eq("10 10 m\n90 90 l\nS\n")
      expect(projection.warnings).to be_empty
    end

    context "when bind runs after the redefinition" do
      let(:source) { "/fill { stroke } bind def /paint { fill } bind def 10 10 moveto 90 90 lineto paint" }

      it "leaves the user-defined name executable" do
        expect(content).to eq("10 10 m\n90 90 l\nS\n")
        expect(projection.warnings).to be_empty
      end
    end

    context "when bind runs before the redefinition" do
      let(:source) { "/paint { fill } bind def /fill { stroke } bind def 10 10 moveto 90 10 lineto 90 90 lineto paint" }

      it "retains the original fill operator" do
        expect(content).to eq("10 10 m\n90 10 l\n90 90 l\nf\n")
        expect(projection.warnings).to be_empty
      end
    end
  end

  context "with a painting procedure defined inside another procedure" do
    { "bind def" => "f", "def" => "S" }.each do |definition, paint|
      context "when setup uses #{definition}" do
        let(:source) do
          <<~PS
            /setup { /paint { fill } def } #{definition}
            /fill { stroke } def setup
            0 0 moveto 10 0 lineto 10 10 lineto closepath paint
          PS
        end

        it "emits #{paint} for the triangle after fill is redefined" do
          expect(content).to eq("0 0 m\n10 0 l\n10 10 l\nh\n#{paint}\n")
          expect(projection.warnings).to be_empty
        end
      end
    end
  end

  context "with a procedure redefined after save" do
    let(:source) do
      <<~PS
        /paint { rectfill } def
        /saved save def /paint { rectstroke } def
        1 2 3 4 paint saved restore 5 6 7 8 paint
      PS
    end

    it "uses the restored definition even when the parser saw the newer body" do
      expect(content).to eq("q\n1 2 3 4 re\nS\nQ\n5 6 7 8 re\nf\n")
      expect(projection.warnings).to be_empty
    end
  end

  context "with excessive procedure expansion before a drawing" do
    def branching_prolog
      levels = (1..17).map { |n| "/p#{n} { p#{n - 1} p#{n - 1} } def" }
      "/p0 {} def #{levels.join(' ')}"
    end

    let(:source) { "#{branching_prolog} /S { stroke } bind def p17 1 2 moveto 3 4 lineto S" }

    it "limits expansion at the call site and still executes the stroke alias" do
      expect(content).to eq("1 2 m\n3 4 l\nS\n")
      expect(projection.warnings.map(&:operator)).to eq(["p17"])
    end

    context "when the expansion limit interrupts a translated marker" do
      let(:source) do
        <<~PS
          #{branching_prolog}
          /line { 10 10 moveto 20 20 lineto stroke } def
          /marker { gsave 50 50 translate 1 dict begin /line {} def p17 end grestore } def
          marker line
        PS
      end

      it "rolls back the marker's graphics and dictionary stacks and runs the next procedure" do
        expect(projection.warnings.map(&:operator)).to eq(["marker"])
        expect(content).to eq("10 10 m\n20 20 l\nS\n")
      end
    end
  end

  context "with a recursive procedure" do
    let(:source) { "/again { again } def again" }

    it "bounds execution and reports the top-level call site" do
      expect(projection.warnings).to eq([described_class::UnsupportedOperator.new(operator: "again", body_index: 3)])
    end

    context "when a nested call changes the caller's state before recursing" do
      let(:source) do
        <<~PS
          /x 20 def /again { again } def
          /marker { /x 90 def 50 50 translate newpath 1 1 2 2 rectfill 80 again } def
          gsave 10 10 moveto 15 marker x lineto stroke grestore
        PS
      end

      it "discards partial paint and preserves the path, operands and definitions" do
        expect(content).to eq("q\n10 10 m\n15 20 l\nS\nQ\n")
        expect(projection.warnings.map(&:operator)).to eq(["marker"])
      end
    end
  end

  context "with many independent calls to a translated marker" do
    let(:source) do
      <<~PS
        %!PS-Adobe-3.0
        %%BoundingBox: 0 0 100 100
        %%EndComments
        /shape { #{'0 0 moveto 1 1 lineto newpath ' * 12} 1 2 3 4 rectfill } def
        /marker { gsave 50 50 translate shape grestore } def
        /line { 10 10 moveto 20 20 lineto stroke } def
        #{'marker ' * 2000}
        line
      PS
    end

    it "paints all markers and draws the final stroke in page coordinates" do
      markers = "q\n1 0 0 1 50 50 cm\n1 2 3 4 re\nf\nQ\n" * 2000
      expect(content).to eq("#{markers}10 10 m\n20 20 l\nS\n")
      expect(projection.warnings).to be_empty
    end
  end

  context "with definitions in a local dictionary" do
    it "restores the built-in scale operator" do
      source = "1 dict begin /scale 2 def end 2 2 scale 0 0 moveto 90 0 lineto 90 90 lineto stroke"
      adapter = described_class.new(Eikogram::Ps.parse(source))
      expect(adapter.document.pages.first.decoded_content).to eq("2 0 0 2 0 0 cm\n0 0 m\n90 0 l\n90 90 l\nS\n")
    end

    it "restores the built-in fill operator" do
      source = "1 dict begin /fill 1 def end 0 0 moveto 90 0 lineto 90 90 lineto fill"
      adapter = described_class.new(Eikogram::Ps.parse(source))
      expect(adapter.document.pages.first.decoded_content).to eq("0 0 m\n90 0 l\n90 90 l\nf\n")
    end

    it "discards the parser's reference to a local procedure after end" do
      source = "1 dict begin /fill { stroke } def end 0 0 moveto 90 0 lineto 90 90 lineto fill"
      adapter = described_class.new(Eikogram::Ps.parse(source))
      expect(adapter.document.pages.first.decoded_content).to eq("0 0 m\n90 0 l\n90 90 l\nf\n")
    end

    it "restores stack operators hidden by local procedures" do
      source = "1 dict begin /mul { add } def end 5 10 mul 20 moveto 60 60 lineto stroke"
      adapter = described_class.new(Eikogram::Ps.parse(source))
      expect(adapter.document.pages.first.decoded_content).to eq("50 20 m\n60 60 l\nS\n")
    end
  end

  context "with numeric definitions in persistent dictionaries" do
    {
      "userdict" => "userdict begin /a 10 def end a a moveto 90 90 lineto stroke",
      "globaldict" => "globaldict begin /a 10 def end a a moveto 90 90 lineto stroke",
      "currentdict" => "10 dict begin /a 10 def currentdict end begin a a moveto 90 90 lineto stroke end",
      "a reopened dictionary" => "/D 10 dict def D begin /a 10 def end D begin a a moveto 90 90 lineto stroke end",
    }.each do |scope, program|
      it "keeps the path origin defined in #{scope}" do
        adapter = described_class.new(Eikogram::Ps.parse(program))
        expect(adapter.document.pages.first.decoded_content).to eq("10 10 m\n90 90 l\nS\n")
      end
    end
  end

  context "with a global procedure shadowed in userdict" do
    let(:source) do
      <<~PS
        globaldict begin /paint { rectfill } def end
        userdict begin /paint { rectstroke } def end
        globaldict begin 1 2 3 4 paint end 5 6 7 8 paint
      PS
    end

    it "finds the definition in the topmost dictionary" do
      expect(content).to eq("1 2 3 4 re\nf\n5 6 7 8 re\nS\n")
    end
  end

  context "with a dictionary reopened after the prolog" do
    {
      "userdict put" => ["userdict /D 10 dict put D begin", "end D begin"],
      "a dictionary literal" => ["/D << >> def D begin", "end D begin"],
      "readonly def" => ["/D 5 dict dup begin", "end readonly def D begin"],
      "load" => ["/D 10 dict def /D load begin", "end /D load begin"],
      "a where guard" => ["/D where { pop } { /D 10 dict def } ifelse D begin", "end D begin"],
      "systemdict" => ["systemdict begin", "end systemdict begin"],
    }.each do |form, (open, reopen)|
      it "retains coordinates defined through #{form}" do
        program = "#{open} /x 10 def #{reopen} x x moveto 90 90 lineto stroke end"
        adapter = described_class.new(Eikogram::Ps.parse(program))
        expect(adapter.document.pages.first.decoded_content).to eq("10 10 m\n90 90 l\nS\n")
      end

      it "executes procedures defined through #{form}" do
        program = "#{open} /m { moveto } bind def #{reopen} 10 10 m 90 90 lineto stroke end"
        adapter = described_class.new(Eikogram::Ps.parse(program))
        expect(adapter.document.pages.first.decoded_content).to eq("10 10 m\n90 90 l\nS\n")
      end
    end

    context "when the guard finds an existing dictionary" do
      let(:source) do
        <<~PS
          /D << /x 10 /m { moveto } >> def
          90 90 /D where { pop } { /D 10 dict def } ifelse
          D begin x x m lineto stroke end
        PS
      end

      it "uses the original entries and removes the dictionary returned by where" do
        expect(content).to eq("10 10 m\n90 90 l\nS\n")
      end
    end

    context "when the guard checks for a built-in operator" do
      let(:source) do
        <<~PS
          /moveto where { pop /D << /x 10 >> def } { /D << /x 50 >> def } ifelse
          D begin x x moveto 90 90 lineto stroke end
        PS
      end

      it "selects the branch for names in systemdict" do
        expect(content).to eq("10 10 m\n90 90 l\nS\n")
      end
    end

    context "with an alias for a readonly dictionary" do
      let(:source) do
        <<~PS
          /D << /x 10 >> def /alias D readonly def
          D /x 50 put alias begin /x 60 def x x moveto 90 90 lineto stroke end
        PS
      end

      it "keeps the original entries and reports writes through both names" do
        expect(content).to eq("10 10 m\n90 90 l\nS\n")
        expect(projection.warnings.map(&:operator)).to include("put", "def")
      end
    end
  end

  context "with a prolog in a named dictionary" do
    let(:source) do
      <<~PS
        /mpldict 11 dict def mpldict begin
        /_d { bind def } bind def
        /m { moveto } _d /l { lineto } _d /cl { closepath } _d
        end
        mpldict begin 10 10 m 90 10 l 90 90 l cl fill end
      PS
    end

    it "runs the prolog procedures when the drawing reopens the dictionary" do
      expect(content).to eq("10 10 m\n90 10 l\n90 90 l\nh\nf\n")
    end
  end

  context "with a saved dictionary and an alias" do
    let(:source) do
      <<~PS
        /D 10 dict def /other D def
        D begin /a 10 def end
        save other begin /a 20 def end D begin a a moveto 30 30 lineto stroke end restore
        other begin a a moveto 90 90 lineto stroke end
      PS
    end

    it "rolls back writes through either name when the dictionary is closed" do
      expect(content).to eq("q\n20 20 m\n30 30 l\nS\nQ\n10 10 m\n90 90 l\nS\n")
    end
  end

  context "when the dictionary stack changes between save and restore" do
    let(:source) do
      <<~PS
        /D 10 dict def
        D begin /paint { rectfill } def end
        save D begin /paint { rectstroke } def restore
        1 2 3 4 paint end
      PS
    end

    it "keeps a pre-existing dictionary open and restores its procedure" do
      expect(content).to eq("q\nQ\n1 2 3 4 re\nf\n")
    end

    context "when a dictionary was closed after save" do
      let(:source) do
        <<~PS
          /paint { rectstroke } def
          10 dict begin /paint { rectfill } def
          save end restore 1 2 3 4 paint
        PS
      end

      it "leaves the enclosing procedure visible" do
        expect(content).to eq("q\nQ\n1 2 3 4 re\nS\n")
      end
    end
  end

  context "with a procedure installed through userdict" do
    let(:source) { "userdict begin /m { moveto } def end 1 1 m 5 5 lineto stroke" }

    it "finds the procedure after end" do
      expect(content).to eq("1 1 m\n5 5 l\nS\n")
    end
  end

  context "with an unresolved numeric redefinition" do
    let(:source) { "/x 10 def /x currentlinewidth def x x moveto 50 50 lineto stroke" }

    it "warns at both uses and skips the move instead of reusing the old number" do
      expect(content).to eq("50 50 l\nS\n")
      expect(projection.warnings.map(&:operator)).to end_with(%w[x x moveto])
    end
  end

  context "with an unresolved procedure redefinition" do
    let(:source) { "/p { stroke } def /p /fill load def 0 0 moveto 9 0 lineto 9 9 lineto p" }

    it "warns at the call instead of executing the old stroke" do
      expect(content).to be_empty
      expect(projection.warnings.map(&:operator)).to end_with(["p"])
    end
  end

  context "with an unresolved argument assigned inside a procedure" do
    let(:source) { "/w 5 def /box { /w exch def 0 0 moveto w 0 lineto stroke } def 40 box currentlinewidth box" }

    it "draws only the first line and warns at the unresolved width" do
      expect(content).to eq("0 0 m\n40 0 l\nS\n0 0 m\nS\n")
      expect(projection.warnings.map(&:operator)).to end_with(%w[w lineto])
    end
  end

  context "with an unresolved definition of a built-in" do
    let(:source) { "/fill /fill load def 0 0 moveto 90 0 lineto 90 90 lineto fill" }

    it "reports the unsupported expression and keeps the fill operator available" do
      expect(content).to eq("0 0 m\n90 0 l\n90 90 l\nf\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[load def])
    end
  end

  context "with numeric definitions" do
    let(:source) { "/a 10 def a a moveto /b a 2 mul 5 add def b a lineto stroke" }

    it "resolves each name use and chained expressions from the program body" do
      expect(content).to eq("10 10 m\n25 10 l\nS\n")
      expect(projection.warnings).to be_empty
    end
  end

  context "with unresolved operands" do
    let(:source) do
      <<~PS
        1 0 div 0 0 setrgbcolor
        4 sqrt setlinewidth
        missing 30 moveto
        0 0 3 0 div 5 rectfill
        0 0 2 3 rectstroke
      PS
    end

    it "warns on the failed computations and their consumers and resumes with fresh operands" do
      expect(content).to eq("0 0 2 3 re\nS\n")
      expected = {
        2 => "div", 5 => "setrgbcolor", 7 => "sqrt", 8 => "setlinewidth",
        9 => "missing", 11 => "moveto", 16 => "div", 18 => "rectfill"
      }
      expect(projection.warnings).to eq(expected.map do |index, name|
        described_class::UnsupportedOperator.new(operator: name, body_index: index)
      end)
    end
  end

  context "with a computed value before the first literal" do
    let(:source) { "count setlinewidth 5 6 7 8 rectstroke" }

    it "does not treat a placeholder as a hand-built operator's width" do
      expect(content).to eq("5 6 7 8 re\nS\n")
      expect(projection.warnings.map(&:operator)).to eq(%w[count setlinewidth])
    end
  end

  context "with unknown and unimplemented operators" do
    let(:source) { "mystery 1 0 0 sethsbcolor 5 6 7 8 rectstroke" }

    it "reports typed warnings at the model indices and continues painting" do
      expected = [
        described_class::UnsupportedOperator.new(operator: "mystery", body_index: 0),
        described_class::UnsupportedOperator.new(operator: "sethsbcolor", body_index: 4),
      ]
      expect(projection.warnings).to eq(expected)
      expect(content).to include("5 6 7 8 re\nS\n")
      expect(page.media_box).to eq([0, 0, 612, 792])
    end
  end

  context "with even-odd clipping" do
    let(:source) { "0 0 moveto 8 8 lineto 0 8 lineto closepath eoclip eofill" }

    it "retains the clipped path for painting" do
      path = "0 0 m\n8 8 l\n0 8 l\nh\n"
      expect(content).to include("#{path}W*\nn\n#{path}f*\n")
    end
  end

  context "with a dashed stroke and a rectangular clip" do
    let(:source) do
      <<~PS
        1 2 moveto 3 4 lineto
        0 0 80 40 rectclip
        0.5 setgray 1 setlinecap 2 setlinejoin 5 setmiterlimit [4 2] 1 setdash
        5 6 moveto 10 20 rlineto stroke
      PS
    end

    it "clears the old path and carries the stroke parameters into the new one" do
      expect(projection.warnings).to be_empty
      expect(content).to eq(<<~CONTENT)
        0 0 80 40 re
        W
        n
        0.5 g
        0.5 G
        1 J
        2 j
        5 M
        [4 2] 1 d
        5 6 m
        15 26 l
        S
      CONTENT
    end
  end

  context "with text inside a saved graphics state" do
    let(:source) do
      <<~PS
        /Courier findfont 10 scalefont setfont 5 20 moveto (A) show
        gsave /Helvetica findfont 8 scalefont setfont 4 7 rmoveto (B) show grestore
        (C) show
      PS
    end

    it "restores both the font and the advanced point" do
      expect(content).to include("15 27 Tm\n/F2 8 Tf\n(B) Tj", "11 20 Tm\n/F1 10 Tf\n(C) Tj")
    end
  end

  context "with Adobe StandardEncoding text" do
    let(:source) do
      "/Helvetica findfont 10 scalefont setfont 0 20 moveto (`') show <D0A9C1> show (X) show"
    end

    it "maps literal and hex strings to the same glyphs in WinAnsi" do
      expect(projection.warnings).to be_empty
      expect(content).to include("(\x91\x92) Tj".b, "(\x97'`) Tj".b)
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
    end

    it "advances by the emitted glyph widths, including straight and curly quotes" do
      # Helvetica AFM widths: 222 + 222, then 1000 + 191 + 333.
      expect(content).to include("4.44 20 Tm", "19.68 20 Tm")
    end
  end

  context "with an undefined code or a glyph missing from WinAnsi" do
    let(:source) { "10 20 moveto <80> show <AE> show (?) show" }

    it "warns on each unsupported show without silently substituting or advancing" do
      expected = [
        described_class::UnsupportedOperator.new(operator: "show", body_index: 4),
        described_class::UnsupportedOperator.new(operator: "show", body_index: 6),
      ]
      expect(projection.warnings).to eq(expected)
      expect(content.scan(" Tj").size).to eq(1)
      expect(content).to include("10 20 Tm\n/F1 12 Tf\n(?) Tj")
    end
  end

  context "with a font-specific encoding" do
    let(:source) { "/Symbol findfont 10 scalefont setfont 0 20 moveto <27A9> show (A) show" }

    it "keeps the native codes and measures the Symbol glyphs suchthat and heart" do
      expect(projection.warnings).to be_empty
      expect(content).to include("('\xA9) Tj".b, "11.92 20 Tm")
    end
  end

  context "with arcs" do
    let(:source) { "10 10 5 0 360 arc closepath stroke 0 0 moveto 10 10 5 0 -90 arcn stroke" }

    it "starts or connects a subpath and uses cubic segments in the requested direction" do
      expect(content.scan(" c\n").size).to eq(5)
      expect(content).to start_with("15 10 m\n")
      expect(content).to include("h\nS\n0 0 m\n15 10 l\n")
      expect(content).to end_with("10 5 c\nS\n")
    end
  end
end
