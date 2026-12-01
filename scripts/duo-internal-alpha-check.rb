# frozen_string_literal: true

require_relative 'ios-internal-alpha'

def check_duo_internal_alpha
  client = AppleRelease::Client.new
  app = JSON.parse(File.read('Config/ReleasePipeline.json')).fetch('apple').fetch('alpha').fetch('ios')
  expected = JSON.parse(File.read('Sources/SpeakCore/Resources/ReleaseTrains.json')).fetch('alpha').fetch('iosBundleIdentifier')
  abort 'Apple app record failed the Alpha identity check' unless client.get("/v1/apps/#{app}").dig('data', 'attributes', 'bundleId') == expected

  groups = client.list("/v1/apps/#{app}/betaGroups?limit=200")
  internal = groups.select { |group| group.dig('attributes', 'isInternalGroup') == true }
  flags = internal.map { |group| group.dig('attributes', 'hasAccessToAllBuilds') }
  puts "Apple reports #{internal.length} internal group(s), #{flags.count(true)} automatic and #{flags.count(nil)} unknown."
  abort 'No eligible existing group; no access changes were made' if internal.empty?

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
    found = testers.any? { |tester| tester.dig('attributes', 'email').to_s.downcase == address }
    puts "Internal group has #{testers.length} tester(s); verified Account Holder member: #{found}."
    testers.length == 1 && found
  end
  abort 'Could not verify a unique existing owner-only internal group' unless owner_only.length == 1

  abort 'Another group can auto-distribute or group settings are unknown' unless internal.all? do |group|
    flag = group.dig('attributes', 'hasAccessToAllBuilds')
    flag == false || (flag == true && group == owner_only.first)
  end
  puts 'Verified one existing owner-only internal group. No Apple records were written.'
end

begin
  check_duo_internal_alpha
rescue IOSProfileBootstrap::ApiError, AppleRelease::CredentialError, KeyError, OpenSSL::PKey::PKeyError
  abort 'Could not read App Store Connect using the existing release credentials'
end
