# Single source of truth for local development signing.
#
# TEAM_ID is the Apple Developer TeamIdentifier (certificate OU and
# provisioning-profile TeamIdentifier). It is intentionally not inferred from
# the parenthesized suffix in `security find-identity` output; that suffix is
# the certificate/account identifier, not the team identifier.
#
# Kept out of source control: copy .env.example to .env and fill in your own
# team ID, or export VITA_TEAM_ID in your shell.
require "pathname"

dotenv_path = Pathname(__dir__).parent.join(".env")
if dotenv_path.exist?
  dotenv_path.readlines.each do |line|
    line = line.strip
    next if line.empty? || line.start_with?("#")
    key, value = line.split("=", 2)
    next unless key && value
    ENV[key.strip] ||= value.strip
  end
end

module VitaSigning
  TEAM_ID = ENV.fetch("VITA_TEAM_ID") do
    abort "VITA_TEAM_ID is not set. Copy scripts/../.env.example to .env and fill in your Apple Developer Team ID."
  end
  DEVELOPMENT_CERTIFICATE = ENV.fetch("VITA_DEVELOPMENT_CERTIFICATE", "Apple Development")
end
