# frozen_string_literal: true

namespace :tax_payroll do
  # Read-only. Writes the Staff Time History v1 file that staff upload on
  # Cornerstone Payroll's Tax time history page; see
  # docs/PAYROLL_STAFF_TIME_HISTORY_EXPORT.md.
  #
  #   OUTPUT=/path/to/export.json [START_DATE=YYYY-MM-DD] [END_DATE=YYYY-MM-DD] \
  #     bin/rails tax_payroll:export_staff_time_history
  desc "Write the Staff Time History v1 export for Cornerstone Payroll (OUTPUT=path, optional START_DATE/END_DATE)"
  task export_staff_time_history: :environment do
    output = ENV["OUTPUT"].to_s.strip
    abort "OUTPUT is required (the JSON file to write)" if output.empty?
    abort "#{output} already exists; choose a new file name" if File.exist?(output) || File.symlink?(output)
    abort "#{File.dirname(output)} isn't a directory; create it or choose another OUTPUT" unless Dir.exist?(File.dirname(output))

    begin
      payload = Payroll::StaffTimeHistoryExporter.new(start_date: ENV["START_DATE"].presence, end_date: ENV["END_DATE"].presence).call
    rescue Payroll::StaffTimeHistoryExporter::InvalidRange, Payroll::CanonicalJson::Error => e
      abort e.message
    end

    # Written beside the target, then moved into place, so a half-written
    # file is never left under the requested name.
    temp = "#{output}.#{Process.pid}.tmp"
    begin
      File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(JSON.generate(payload)) }
      begin
        # link refuses an existing name, so nothing is ever overwritten.
        File.link(temp, output)
      rescue Errno::EEXIST
        abort "#{output} already exists; choose a new file name"
      rescue Errno::EPERM, Errno::EXDEV, NotImplementedError
        # A file system without hard links: move it, after checking again.
        abort "#{output} already exists; choose a new file name" if File.exist?(output) || File.symlink?(output)

        FileUtils.mv(temp, output)
      end
    ensure
      FileUtils.rm_f(temp)
    end

    manifest = payload["manifest"]
    expected = manifest["expected"]
    puts "Wrote #{output}"
    puts "Export #{manifest['export_id']}: #{manifest.dig('range', 'start')} to #{manifest.dig('range', 'end')}, " \
         "#{manifest['chunk_count']} chunk(s), #{expected['entries']} entries, #{expected['allocations']} splits, " \
         "#{expected['exports']} saved exports, #{expected['practice_references']} practice references"
  end
end
