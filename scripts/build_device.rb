#!/usr/bin/env ruby

require "pathname"
require "rbconfig"
require_relative "signing_config"

device_id = ARGV.fetch(0) do
  abort "Usage: ruby scripts/build_device.rb <device-identifier> [derived-data-path]"
end
derived_data_path = ARGV[1] || "/private/tmp/vita-derived-device"

unless device_id.match?(/\A[0-9A-Fa-f-]{12,}\z/)
  abort "Invalid device identifier: #{device_id}"
end

root = Pathname(__dir__).parent
project = root.join("VITA.xcodeproj").to_s

command = [
  "xcodebuild",
  "-project", project,
  "-scheme", "VITA",
  "-destination", "id=#{device_id}",
  "-derivedDataPath", derived_data_path,
  "-allowProvisioningUpdates",
  "DEVELOPMENT_TEAM=#{VitaSigning::TEAM_ID}",
  "CODE_SIGN_STYLE=Automatic",
  "CODE_SIGN_IDENTITY=#{VitaSigning::DEVELOPMENT_CERTIFICATE}",
  "CODE_SIGNING_ALLOWED=YES",
  "CODE_SIGNING_REQUIRED=YES",
  # Allow standalone device launches without Xcode's debug dylib loader.
  "ENABLE_DEBUG_DYLIB=NO",
  "build"
]

warn "Signing VITA with Team ID #{VitaSigning::TEAM_ID} (#{VitaSigning::DEVELOPMENT_CERTIFICATE})"
build_status = system(*command)
exit(1) unless build_status

app_path = root.join(derived_data_path, "Build/Products/Debug-iphoneos/VITA.app").to_s
verify_script = File.join(__dir__, "verify_device_signing.rb")
exec(RbConfig.ruby, verify_script, app_path, device_id)
