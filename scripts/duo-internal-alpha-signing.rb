# frozen_string_literal: true

require_relative 'release-apple'
require_relative 'ensure-ios-app-store-profile'

# Only reuse profiles exposed by Apple. This workflow cannot register App IDs
# or call the standard profile helper's create, delete or repair paths.
class InternalAlphaProfiles < IOSProfileEnsure::Ensurer
  def existing_profile
    resources = fetch_bundle
    certificate = find_certificate
    candidates = @client.list("/v1/bundleIds/#{resources.fetch('id')}/profiles?limit=200")
    profile = candidates.find do |item|
      item.fetch('attributes').values_at('profileType', 'profileState') == %w[IOS_APP_STORE ACTIVE] &&
        usable?(item, certificate.fetch('id'))
    end
    decode(profile) if profile
  end
end

config = JSON.parse(File.read('Sources/SpeakCore/Resources/ReleaseTrains.json')).fetch('alpha')
bundle, group, watch_group, ios_cloud, mac_cloud = config.values_at('iosBundleIdentifier',
  'iosAppGroup', 'watchAppGroup', 'iosCloudContainer', 'cloudContainer')
group_key = 'com.apple.security.application-groups'
cloud_key = 'com.apple.developer.icloud-container-identifiers'
client = AppleRelease::Client.new
directory = ARGV.fetch(0)
profiles = [
  ['ios-appstore', bundle, group, 'IOS_APPSTORE_PROFILE', [ios_cloud, mac_cloud]],
  ['ios-widget-appstore', "#{bundle}.JustSpeakToItWidgetExtension", group, 'IOS_WIDGET_APPSTORE_PROFILE'],
  ['ios-keyboard-appstore', "#{bundle}.keyboard", group, 'IOS_KEYBOARD_APPSTORE_PROFILE'],
  ['ios-share-appstore', "#{bundle}.share", group],
  ['watch-appstore', "#{bundle}.watchkitapp", watch_group],
  ['watch-widget-appstore', "#{bundle}.watchkitapp.widget", watch_group]
]
profiles.each do |name, identifier, app_group, fallback, containers|
  entitlements = {group_key => [app_group]}
  entitlements[cloud_key] = containers if containers
  begin
    bytes = InternalAlphaProfiles.new(client: client, bundle_id: identifier,
      certificate_serial: ENV.fetch('IOS_CERT_SERIAL'), required: entitlements, exact: entitlements.keys).existing_profile
  rescue IOSProfileEnsure::ValidationError, IOSProfileEnsure::ApiError
    bytes = nil
  end
  if !bytes && fallback
    encoded = ENV.fetch(fallback)
    abort "Missing existing provisioning profile for #{identifier}" if encoded.empty?

    bytes = Base64.strict_decode64(encoded.delete(" \r\n\t"))
  end
  File.binwrite(File.join(directory, "#{name}.provisionprofile"), bytes) if bytes
end
