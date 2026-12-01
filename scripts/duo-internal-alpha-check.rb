# frozen_string_literal: true

require_relative 'ios-internal-alpha'

def check_duo_internal_alpha
  client = AppleRelease::Client.new
  app = JSON.parse(File.read('Config/ReleasePipeline.json')).fetch('apple').fetch('alpha').fetch('ios')
  expected = JSON.parse(File.read('Sources/SpeakCore/Resources/ReleaseTrains.json')).fetch('alpha').fetch('iosBundleIdentifier')
  abort 'Apple app record failed the Alpha identity check' unless client.get("/v1/apps/#{app}").dig('data', 'attributes', 'bundleId') == expected

  groups = client.list("/v1/apps/#{app}/betaGroups?limit=200")
  internal = groups.select { |group| group.dig('attributes', 'isInternalGroup') == true }
  auto = internal.count { |group| group.dig('attributes', 'hasAccessToAllBuilds') != false }
  puts "Apple reports #{internal.length} existing internal group(s); #{auto} can auto-distribute or lack explicit settings."
  abort 'No eligible existing group; no access changes were made' if internal.empty?
  abort 'Internal-only upload blocked by automatic distribution or incomplete group settings' if auto.positive?

  users = client.list('/v1/users?filter%5Broles%5D=ACCOUNT_HOLDER&limit=50')
  owners = users.select do |item|
    attrs = item.fetch('attributes')
    attrs['lastName'].to_s.casecmp('Mitchelmore').zero? && attrs['firstName'].to_s.match?(/\AChris(?:topher)?\z/i)
  end
  abort 'Could not verify a unique matching Account Holder' unless owners.length == 1

  address = owners.first.dig('attributes', 'username').to_s.downcase
  abort 'Apple did not return an Account Holder sign-in address' if address.empty?

  owner_only = internal.select do |group|
    testers = client.list("/v1/betaGroups/#{group.fetch('id')}/betaTesters?limit=200")
    testers.length == 1 && testers.first.dig('attributes', 'email').to_s.downcase == address
  end
  abort 'Could not verify a unique existing owner-only internal group' unless owner_only.length == 1

  puts 'Verified one existing owner-only internal group. No Apple records were written.'
end

begin
  check_duo_internal_alpha
rescue IOSProfileBootstrap::ApiError, AppleRelease::CredentialError, KeyError, OpenSSL::PKey::PKeyError
  abort 'Could not read App Store Connect using the existing release credentials'
end
