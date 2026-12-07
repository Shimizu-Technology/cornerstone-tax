# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::CanonicalJson do
  # Both vectors were computed independently in Python with
  # json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
  # and SHA-256 of the UTF-8 bytes. The first is the one Cornerstone Payroll's
  # spec pins for Timekeeping::StaffTimeHistory.checksum, so a Tax export
  # hashes exactly as Payroll's importer checks it.
  describe "checksums" do
    let(:payroll_golden_value) do
      { "entries" => [ { "id" => 1, "hours" => 2.5, "paid" => false, "note" => nil, "tags" => [ [ 1, 2 ], [] ] },
                       { "id" => 2, "hours" => 1.0, "text" => "Réunion – 会計 😀 a/b", "rate" => 0.1 } ],
        "flag" => false, "none" => nil }
    end

    it "matches Payroll's golden vector byte for byte" do
      expect(described_class.generate(payroll_golden_value))
        .to eq('{"entries":[{"hours":2.5,"id":1,"note":null,"paid":false,"tags":[[1,2],[]]},' \
               '{"hours":1.0,"id":2,"rate":0.1,"text":"Réunion – 会計 😀 a/b"}],"flag":false,"none":null}')
      expect(described_class.checksum(payroll_golden_value)).to eq("2d4da93c8a1e53a7ee67443910b9c94219534a19715f5054fe1fc1d1cd6a1738")
    end

    it "matches Python for escapes, unescaped UTF-8 and slash, key order and numbers" do
      value = {
        "z" => { "b" => true, "a" => [ nil, false, 0, -3, 9_007_199_254_740_991 ] },
        "hours" => [ 8, 2.25, 0.07, 100, 1.0, 0.1 ],
        "text" => "quote \" backslash \\ slash / tab\t newline\n bell\u0007 unit\u001f del\u007f sep  é 会計 😀",
        "absent_vs_null" => { "present" => nil }, "empty" => {}, "Z" => "upper sorts first", "10" => "digit key", "é" => "non-ascii key"
      }

      expect(described_class.generate(value)).to eq(
        "{\"10\":\"digit key\",\"Z\":\"upper sorts first\",\"absent_vs_null\":{\"present\":null},\"empty\":{}," \
        "\"hours\":[8,2.25,0.07,100,1.0,0.1]," \
        "\"text\":\"quote \\\" backslash \\\\ slash / tab\\t newline\\n bell\\u0007 unit\\u001f del\u007f sep  é 会計 😀\"," \
        "\"z\":{\"a\":[null,false,0,-3,9007199254740991],\"b\":true},\"é\":\"non-ascii key\"}"
      )
      expect(described_class.checksum(value)).to eq("6c603d6d49cd9972f512e67612e1a2cc11f46e8845d4262af6fdf7d52bf17a00")
    end

    it "keeps false apart from null, and an absent key apart from a null one" do
      expect(described_class.checksum("a" => false)).not_to eq(described_class.checksum("a" => nil))
      expect(described_class.checksum("present" => nil)).to eq("924c481da1aca4bbd856f20e4aaef20f67c34fccd0b5e27cb2647b8c45ee21ac")
      expect(described_class.checksum({})).to eq("44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a")
    end

    it "sorts keys whatever order they were written in, and reads symbol keys like string keys" do
      expect(described_class.checksum("b" => 1, "a" => { "d" => 2, "c" => 3 })).to eq(described_class.checksum("a" => { "c" => 3, "d" => 2 }, "b" => 1))
      expect(described_class.checksum(payroll_golden_value.deep_symbolize_keys)).to eq(described_class.checksum(payroll_golden_value))
    end

    it "refuses NaN and Infinity" do
      expect { described_class.generate("hours" => Float::NAN) }.to raise_error(JSON::GeneratorError)
      expect { described_class.generate("hours" => Float::INFINITY) }.to raise_error(JSON::GeneratorError)
    end
  end

  describe ".normalize" do
    it "writes whole numbers as integers and other decimals as plain floats, so the browser round trip keeps the checksum" do
      normalized = described_class.normalize("a" => BigDecimal("8.00"), "b" => BigDecimal("2.50"), "c" => 1.0, "d" => 0.07, "e" => BigDecimal("0"))

      expect(normalized).to eq("a" => 8, "b" => 2.5, "c" => 1, "d" => 0.07, "e" => 0)
      expect(normalized.values_at("a", "c", "e")).to all(be_an(Integer))
      expect(described_class.generate(normalized)).to eq('{"a":8,"b":2.5,"c":1,"d":0.07,"e":0}')
    end

    it "writes dates and times as ISO 8601 (times in UTC) and keys as strings" do
      at = Time.utc(2026, 3, 2, 22, 0, 0).in_time_zone("Pacific/Guam")

      expect(described_class.normalize(day: Date.new(2026, 3, 2), at: at, kind: :tax_return, list: [ nil, true ]))
        .to eq("day" => "2026-03-02", "at" => "2026-03-02T22:00:00Z", "kind" => "tax_return", "list" => [ nil, true ])
    end

    it "writes a DateTime as UTC, ahead of Date, and leaves a plain Time as it was" do
      datetime = DateTime.new(2026, 3, 3, 8, 0, 0, "+10:00")
      local = Time.new(2026, 3, 3, 8, 0, 0, "+10:00")

      expect(described_class.normalize(datetime)).to eq("2026-03-02T22:00:00Z")
      expect(described_class.normalize(local)).to eq("2026-03-02T22:00:00Z")
      expect(local.utc_offset).to eq(10 * 3600)
      expect(local).not_to be_utc
      expect(described_class.timestamp(nil)).to be_nil
    end

    it "never writes a whole number as a float, even a BigDecimal Float can't tell from one" do
      normalized = described_class.normalize("a" => BigDecimal("1.00000000000000001"), "b" => BigDecimal("2.9999999999999999999"))

      expect(normalized).to eq("a" => 1, "b" => 3)
      expect(normalized.values).to all(be_an(Integer))
      expect(described_class.generate(normalized)).to eq('{"a":1,"b":3}')
    end

    it "refuses numbers the two sides would write differently" do
      [ Float::NAN, Float::INFINITY, -Float::INFINITY, BigDecimal("NaN"), 0.00001, 1e20, 2**53, BigDecimal("1e400") ].each do |value|
        expect { described_class.normalize(value) }.to raise_error(described_class::Error)
      end
    end

    it "refuses text that isn't UTF-8 and values JSON can't carry" do
      expect { described_class.normalize("\xFF".dup.force_encoding("UTF-8")) }.to raise_error(described_class::Error)
      expect { described_class.normalize(Object.new) }.to raise_error(described_class::Error)
    end
  end
end
