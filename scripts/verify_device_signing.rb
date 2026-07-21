#!/usr/bin/env ruby

require "open3"
require "json"
require_relative "signing_config"

app_path = ARGV.fetch(0) { abort "Usage: ruby scripts/verify_device_signing.rb <VITA.app>" }
device_id = ARGV[1]

codesign_output, codesign_status = Open3.capture2e(
  "/usr/bin/codesign", "-dvvv", "--verbose=4", app_path
)
abort codesign_output unless codesign_status.success?

team_id = codesign_output[/^TeamIdentifier=(.+)$/, 1]
authority = codesign_output[/^Authority=(Apple Development.+)$/, 1]

unless team_id == VitaSigning::TEAM_ID
  abort "Unexpected TeamIdentifier: #{team_id.inspect}; expected #{VitaSigning::TEAM_ID}"
end
unless authority&.start_with?(VitaSigning::DEVELOPMENT_CERTIFICATE)
  abort "Unexpected signing authority: #{authority.inspect}"
end

verify_output, verify_status = Open3.capture2e(
  "/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", app_path
)
abort verify_output unless verify_status.success?

profile_path = File.join(app_path, "embedded.mobileprovision")
profile_xml, profile_status = Open3.capture2("/usr/bin/security", "cms", "-D", "-i", profile_path)
abort "Unable to decode embedded provisioning profile" unless profile_status.success?

def extract_profile_value(profile_xml, key_path, format = "raw")
  value, status = Open3.capture2(
    "/usr/bin/plutil", "-extract", key_path, format, "-o", "-", "-", stdin_data: profile_xml
  )
  abort "Unable to read provisioning profile key #{key_path}" unless status.success?
  value.strip
end

profile_team = extract_profile_value(profile_xml, "TeamIdentifier.0")
profile_app_id = extract_profile_value(profile_xml, "Entitlements.application-identifier")
profile_devices = JSON.parse(extract_profile_value(profile_xml, "ProvisionedDevices", "json"))

unless profile_team == VitaSigning::TEAM_ID
  abort "Unexpected provisioning-profile TeamIdentifier: #{profile_team.inspect}"
end
unless profile_app_id.start_with?("#{VitaSigning::TEAM_ID}.")
  abort "Unexpected provisioning-profile application-identifier: #{profile_app_id.inspect}"
end
if device_id && !profile_devices.include?(device_id)
  abort "Device #{device_id} is not registered in the embedded provisioning profile"
end

device_note = device_id ? ", Device=#{device_id}" : ""
puts "Signing verified: TeamIdentifier=#{team_id}, ProfileTeam=#{profile_team}, Authority=#{authority}#{device_note}"
