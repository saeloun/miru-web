# frozen_string_literal: true

require "json"
require "digest"

module Rav1eVendor
  INPUTS = JSON.parse(File.read(File.join(__dir__, "inputs.json"))).freeze

  def self.key_mount(text)
    rows = text.lines.map(&:split).select { |row| row[1] == "/run/miru-rav1e-keys" }
    raise "Expected one scoped key tmpfs" unless rows.length == 1 && rows.first[2] == "tmpfs"
    flags = rows.first.fetch(3).split(",")
    raise "Key tmpfs must allow execution" if flags.include?("noexec") || !%w[rw nosuid nodev].all? { |flag| flags.include?(flag) }
    flags.join(",")
  end

  def self.qualification(manifest, bytes, inventory)
    raise "Qualification receipt changed" unless Digest::SHA256.hexdigest(bytes) == manifest.fetch("qualification_sha256")
    proof = JSON.parse(bytes)
    expected = { "upstream_workspace_tests" => "passed", "soname" => "librav1e.so.0.8",
      "headers" => "identical", "dynamic_exports" => "identical", "encoded_codec" => "av1",
      "decoded_frames" => 2, "decoded_bytes" => 12288, "complete_abi_or_dlopen_coverage" => "UNKNOWN" }
    raise "Required qualification missing" unless expected.all? { |key, value| proof[key] == value }
    raise "Runtime package closure changed" unless Digest::SHA256.hexdigest(inventory.lines.sort.join) == proof.fetch("runtime_apk_inventory_sha256")
    raise "Qualified library identity missing" unless proof.fetch("local_library_sha256").match?(/\A[0-9a-f]{64}\z/)
    proof
  end

  def self.inventory(text)
    rows = text.lines.map(&:strip).reject(&:empty?)
    raise "Malformed package inventory" unless rows.all? { |r| r.match?(/\A[\w+.-]+-[0-9][\w+.-]*\z/) } && rows.uniq == rows
    rows.sort
  end

  def self.vendor(installed, policy)
    expected = "rav1e-libs-#{INPUTS.fetch('vendor_version')}"
    raise "Installed vendor version changed" unless inventory(installed).grep(/^rav1e-libs-/) == [expected]
    version = nil
    offered = []
    policy.each_line do |line|
      if (match = line.match(/\A  ([0-9][^\s:]*):\s*\z/))
        version = match[1]
      elsif line.match?(%r{\A    https://dl-cdn\.alpinelinux\.org/alpine/v3\.24/(?:main|community)(?:/|\s|$)})
        raise "Repository without version" unless version
        offered << version
      elsif line.strip.start_with?("http:", "https:")
        raise "Unexpected vendor repository"
      end
    end
    raise "Fresh vendor offer missing or changed" unless offered.uniq == [INPUTS.fetch("vendor_version")]
  end

  def self.freeze_packages(before, after)
    original = inventory(before)
    current = inventory(after)
    prefix = /^rav1e-libs-/
    raise "Unexpected original package" unless original.grep(prefix) == ["rav1e-libs-#{INPUTS.fetch('vendor_version')}"]
    raise "Unexpected local package" unless current.grep(prefix) == ["rav1e-libs-#{INPUTS.fetch('local_version')}"]
    raise "Unrelated package changed" unless original.reject { |r| r.match?(prefix) } == current.reject { |r| r.match?(prefix) }
  end

  def self.source(directory)
    { "Cargo.lock" => "patched_lock_sha256", "Cargo.toml" => "cargo_toml_sha256" }.each do |file, pin|
      raise "Source/lock changed" unless Digest::SHA256.file(File.join(directory, file)).hexdigest == INPUTS.fetch(pin)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  mode, *paths = ARGV
  case mode
  when "mount" then puts "Key tmpfs flags: #{Rav1eVendor.key_mount(File.read(paths.fetch(0)))}"
  when "vendor" then Rav1eVendor.vendor(File.read(paths.fetch(0)), File.read(paths.fetch(1)))
  when "freeze" then Rav1eVendor.freeze_packages(File.read(paths.fetch(0)), File.read(paths.fetch(1)))
  when "source" then Rav1eVendor.source(paths.fetch(0))
  else abort "Unknown rav1e guard"
  end
end
