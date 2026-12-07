# frozen_string_literal: true

require "bigdecimal"
require "digest"
require "json"

module Payroll
  # The JSON bytes Cornerstone Payroll hashes to check a Staff Time History v1
  # chunk (docs/PAYROLL_STAFF_TIME_HISTORY_EXPORT.md). Payroll's reference is
  # Timekeeping::StaffTimeHistory.checksum: SHA-256 of JSON.generate with every
  # object's keys sorted, recursively. It equals Python's
  # json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False):
  # compact, UTF-8 text written as itself, "/" unescaped, false and null kept
  # apart, an absent key different from a null one.
  #
  # Payroll's upload page reads the file with the browser's JSON.parse and
  # posts each chunk back with JSON.stringify, which writes 1.0 as 1; Payroll
  # then hashes the chunk it received. So normalize writes a whole number as an
  # Integer (8, never 8.0), keeps other numbers as plain decimals, and refuses
  # anything that would hash differently on the two sides: NaN, Infinity and
  # numbers Ruby would write in exponent form.
  module CanonicalJson
    class Error < ArgumentError; end

    # JavaScript reads integers above this back as a different number.
    MAX_SAFE_INTEGER = (2**53) - 1

    module_function

    def checksum(value)
      Digest::SHA256.hexdigest(generate(value))
    end

    def generate(value)
      JSON.generate(canonical(value))
    end

    # Payroll's canonical form: keys as strings, sorted; arrays in order.
    def canonical(value)
      case value
      when Hash then value.keys.map(&:to_s).sort.to_h { |key| [ key, canonical(value.key?(key) ? value[key] : value[key.to_sym]) ] }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end

    # value as plain JSON types (Hash with String keys, Array, String,
    # Integer, Float, true, false, nil) that survive the browser round trip
    # with the same checksum. Raises Error for anything that can't.
    def normalize(value)
      case value
      when Hash then value.to_h { |key, item| [ key.to_s, normalize(item) ] }
      when Array then value.map { |item| normalize(item) }
      when String then text(value)
      when Symbol then text(value.to_s)
      when true, false, nil then value
      when Integer then integer(value)
      when Float, BigDecimal then number(value)
      when Time, ActiveSupport::TimeWithZone, DateTime then timestamp(value)
      when Date then value.iso8601
      else raise Error, "#{value.class} can't be written to the export"
      end
    end

    # A time as UTC ISO 8601 to the second ("2026-03-02T22:00:00Z"), or nil.
    def timestamp(value)
      return nil if value.nil?

      # getutc leaves a plain Time as it was; utc would change it in place.
      (value.respond_to?(:getutc) ? value.getutc : value.utc).iso8601
    end

    def text(value)
      string = value.encoding == Encoding::UTF_8 ? value : value.encode(Encoding::UTF_8)
      raise Error, "text isn't valid UTF-8" unless string.valid_encoding?

      string
    end

    def integer(value)
      raise Error, "#{value} is too large to send as a number" if value.abs > MAX_SAFE_INTEGER

      value
    end

    def number(value)
      raise Error, "#{value} isn't a finite number" unless value.finite?

      decimal = BigDecimal(value.to_s)
      return integer(decimal.to_i) if decimal.frac.zero?

      float = decimal.to_f
      raise Error, "#{value} isn't a finite number" unless float.finite?
      # More digits than a Float holds: JavaScript reads it as the whole number.
      return integer(float.to_i) if (float % 1).zero?
      raise Error, "#{value} would be written in exponent form" if float.to_s.include?("e")

      float
    end
  end
end
