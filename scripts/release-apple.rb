#!/usr/bin/env ruby
# frozen_string_literal: true
# Uses Apple's published OpenAPI contract. Upload, beta review and public
# availability are different states; none is inferred from xcodebuild success.
require_relative 'create-ios-app-store-profile'
require_relative 'apple-release-credentials'
require_relative 'mac-review-notes'
require 'time'
require 'tmpdir'
require 'digest'

require_relative 'internal-alpha-audience'

module AppleRelease
  class Client < IOSProfileBootstrap::Client
    def initialize(env: ENV, op_reader: OpReader.new)
      case env.fetch('APP_STORE_CONNECT_CREDENTIAL_SOURCE', 'environment')
      when '1password'
        @key_id, @issuer, @key = VaultCredentials.load(env: env, reader: op_reader)
      when 'environment'
        @key_id = env.fetch('APP_STORE_CONNECT_KEY_ID', 'S747NJ9DZY')
        @issuer = env.fetch('APP_STORE_CONNECT_ISSUER_ID')
        @key = OpenSSL::PKey.read(File.read(env.fetch('APP_STORE_CONNECT_KEY_PATH', File.expand_path("~/.appstoreconnect/private_keys/AuthKey_#{@key_id}.p8"))))
      else
        raise CredentialError.new(:source)
      end
    end

    def request(method:, path:, body: nil)
      # Renew for every request, including long processing/review reconciliation.
      @transport = IOSProfileBootstrap::HttpTransport.new(api_base: 'https://api.appstoreconnect.apple.com',
        token: IOSProfileBootstrap.jwt_token(key_id: @key_id, issuer_id: @issuer, private_key: @key))
      attempts = 0
      begin
        attempts += 1
        super
      rescue IOSProfileBootstrap::ApiError => error
        # Only reads are safe to retry: never replay review submissions or writes.
        raise unless method == Net::HTTP::Get && [429, 500, 502, 503, 504].include?(error.status) && attempts < 3
        retry_pause(attempts)
        retry
      end
    end

    def retry_pause(attempt)
      sleep(attempt)
    end

    def patch(path, body)
      request(method: Net::HTTP::Patch, path: path, body: body)
    end

    def list(path)
      results = []
      loop do
        page = get(path)
        results.concat(page.fetch('data'))
        path = page.dig('links', 'next')
        break unless path
      end
      results
    end
  end

  def self.relationship(type, id)
    {data: {type: type, id: id}}
  end

  class Delivery
    def initialize(client:, manifest:, surface:, repo: ENV.fetch('GITHUB_REPOSITORY', 'crmitchelmore/justspeaktoit'))
      @client, @manifest, @surface, @repo = client, manifest, surface, repo
      @item = manifest.fetch('surfaces').fetch(surface)
      raise 'Notes changed after approval' unless Digest::SHA256.hexdigest(@item.fetch('notes')) == @item.fetch('notesHash')
      raise 'Store notes changed after approval' unless Digest::SHA256.hexdigest(@item.fetch('storeNotes')) == @item.fetch('storeNotesHash')
      @train = manifest.fetch('train')
      if manifest.key?('internalAudiencePin')
        raise 'Invalid internal Alpha manifest' unless @train == 'alpha' && surface == 'ios' &&
          manifest['alphaIOSOnly'] == true && manifest['internalAudiencePin'].is_a?(String) &&
          InternalAlphaAudience::PIN.match?(manifest['internalAudiencePin'])
      end
      if manifest.key?('publicationScope')
        raise 'Invalid Stable publication scope' unless @train == 'stable' && %w[all ios-only].include?(manifest['publicationScope'])
        raise 'Apple surface is outside the approved publication scope' if manifest['publicationScope'] == 'ios-only' && surface != 'ios'
      end
      @pipeline = JSON.parse(File.read('Config/ReleasePipeline.json'))
      @app = @pipeline.fetch('apple').fetch(@train).fetch(surface)
      raise "Alpha App Store Connect record not configured for #{surface}" unless @app
      config = JSON.parse(File.read('Sources/SpeakCore/Resources/ReleaseTrains.json')).fetch(@train)
      @bundle = config.fetch(surface == 'ios' ? 'iosBundleIdentifier' : 'storeMacBundleIdentifier')
      actual = client.get("/v1/apps/#{@app}").dig('data', 'attributes', 'bundleId')
      raise 'App record belongs to different identity' unless actual == @bundle
    end

    def build
      query = URI.encode_www_form('filter[app]' => @app, 'filter[version]' => @item.fetch('build'),
        'filter[preReleaseVersion.version]' => @item.fetch('version'), 'limit' => 20)
      items = @client.list("/v1/builds?#{query}")
      raise 'Multiple builds match manifest' if items.length > 1
      items.first
    end

    # Apple rejects some binaries only after the upload succeeded (for example
    # ITMS-90626). Such an upload never becomes a /v1/builds record, so its
    # outcome is read from the app's buildUploads (App Store Connect API 4.1).
    def latest_upload
      platform = @surface == 'ios' ? 'IOS' : 'MAC_OS'
      query = URI.encode_www_form('filter[cfBundleVersion]' => @item.fetch('build'),
        'filter[cfBundleShortVersionString]' => @item.fetch('version'), 'filter[platform]' => platform, 'limit' => 50)
      @client.list("/v1/apps/#{@app}/buildUploads?#{query}").max_by do |upload|
        upload.dig('attributes', 'uploadedDate') || upload.dig('attributes', 'createdDate') || ''
      end
    end

    def failed_upload
      upload = latest_upload
      upload if upload&.dig('attributes', 'state', 'state') == 'FAILED'
    end

    def reject_failed_upload!(upload)
      errors = Array(upload.dig('attributes', 'state', 'errors')).map do |error|
        {code: error['code'], description: error['description']}
      end
      receipt('invalid', nil, appleBuildUploadID: upload['id'], appleErrors: errors)
      details = errors.map { |error| [error[:code], error[:description]].compact.join(': ') }
      details = ['Apple reported no error detail'] if details.empty?
      raise "Apple processing FAILED for #{@surface} #{@item.fetch('version')} (#{@item.fetch('build')}); " \
        "allocate a new build attempt after fixing:\n#{details.join("\n")}"
    end

    def receipt(status, build, extra = {})
      data = {source: @manifest.fetch('source'), build: @item.fetch('build'), notesHash: @item.fetch('notesHash'),
        status: status, assets: {}, appleBuildID: build&.fetch('id'), checkedAt: Time.now.utc.iso8601}.merge(extra)
      expiry = build&.dig('attributes', 'expirationDate')
      data[:expirationDate] = expiry
      data[:expiresSoon] = !!(expiry && Time.parse(expiry) <= Time.now + 7 * 86_400)
      Dir.mktmpdir('apple-release-') do |dir|
        path = File.join(dir, "#{@surface}-receipt.json")
        File.write(path, JSON.pretty_generate(data) + "\n")
        raise 'Cannot persist Apple receipt' unless system('gh', 'release', 'upload', @manifest.fetch('tag'), path, '--clobber', '--repo', @repo)
      end
      puts "#{@surface}: #{status} (#{@item.fetch('version')} #{@item.fetch('build')})"
    end

    def internal_audience
      InternalAlphaAudience.new(client: @client, app: @app, pin: @manifest.fetch('internalAudiencePin'))
    end

    def distribute(wait_seconds: 600)
      deadline = Time.now + wait_seconds
      loop do
        found = build
        if found && found.dig('attributes', 'processingState') == 'VALID'
          if @manifest.key?('internalAudiencePin')
            raise 'Internal Alpha build number does not match the manifest' unless found.dig('attributes', 'version') == @item.fetch('build')
            ready = internal_audience.check!(build: found)
            puts 'Awaiting exclusive internal assignment or Apple readiness' unless ready
            return receipt(ready ? 'verified' : 'processing', found, distribution: 'internal_only',
              audiencePin: @manifest.fetch('internalAudiencePin'))
          end
          raise 'Expired TestFlight build' if found.dig('attributes', 'expired')
          raise 'Internal-only archive cannot be publicly tested' if @train == 'alpha' && found.dig('attributes', 'buildAudienceType') == 'INTERNAL_ONLY'
          # Stable processing validates the candidate, never distributes a beta.
          return receipt('verified', found, distribution: 'app_store_candidate', groups: []) if @train == 'stable'
          return assign(found)
        end
        if found && %w[FAILED INVALID].include?(found.dig('attributes', 'processingState'))
          receipt('invalid', found)
          raise 'Apple rejected the uploaded binary; allocate a new build attempt'
        end
        unless found
          upload = failed_upload
          reject_failed_upload!(upload) if upload
        end
        if Time.now >= deadline
          receipt('processing', found)
          return
        end
        puts "Waiting for #{@surface} build processing"
        sleep 30
      end
    end

    # New Alpha app records need app-level beta copy as well as build notes.
    # Preserve owner-authored text and repair only missing English descriptions.
    def ensure_beta_description
      raise 'Only Alpha may configure beta metadata' unless @train == 'alpha'
      description = 'Just Speak to It Alpha is a preview of our dictation and voice tools. '
      description += 'Test recording, transcription, text delivery and history. '
      description += 'Alpha installs separately from the stable app and keeps separate settings and data.'
      path = "/v1/apps/#{@app}/betaAppLocalizations"
      locales = @client.list(path)
      if locales.empty?
        begin
          @client.post('/v1/betaAppLocalizations', data: {type: 'betaAppLocalizations',
            attributes: {locale: 'en-GB', description: description},
            relationships: {app: AppleRelease.relationship('apps', @app)}})
        rescue IOSProfileBootstrap::ConflictError
          # Another worker may have created it; the read-back below must prove it.
        end
      else
        locales.each do |locale|
          next unless locale.dig('attributes', 'description').to_s.strip.empty?
          raise 'Missing non-English beta description requires translated copy' unless locale.dig('attributes', 'locale').to_s.start_with?('en')
          @client.patch("/v1/betaAppLocalizations/#{locale.fetch('id')}", data: {
            type: 'betaAppLocalizations', id: locale.fetch('id'), attributes: {description: description}})
        end
      end
      verified = @client.list(path)
      raise 'Beta description write was not observed' if verified.empty? || verified.any? { |l| l.dig('attributes', 'description').to_s.strip.empty? }
    end

    # Reuse the owner's existing contact information without embedding it in Git.
    # Only fill empty Alpha fields; Stable is read-only.
    def ensure_beta_review_information
      raise 'Only Alpha may configure beta metadata' unless @train == 'alpha'
      path = "/v1/apps/#{@app}/betaAppReviewDetail"
      detail = @client.get(path).fetch('data')
      attrs = detail.fetch('attributes')
      required = %w[contactFirstName contactLastName contactPhone contactEmail]
      missing = required.select { |key| attrs[key].to_s.strip.empty? }
      unless missing.empty?
        stable = @pipeline.fetch('apple').fetch('stable').fetch(@surface)
        source = @client.get("/v1/apps/#{stable}/betaAppReviewDetail").fetch('data').fetch('attributes')
        if missing.any? { |key| source[key].to_s.strip.empty? }
          versions = @client.list("/v1/apps/#{stable}/appStoreVersions?limit=200")
          versions.each do |version|
            review = @client.get("/v1/appStoreVersions/#{version.fetch('id')}/appStoreReviewDetail")['data']
            next unless review
            required.each { |key| source[key] = review.fetch('attributes')[key] if source[key].to_s.strip.empty? }
            break if missing.all? { |key| !source[key].to_s.strip.empty? }
          end
        end
        unavailable = missing.select { |key| source[key].to_s.strip.empty? }
        raise "Owner review information missing: #{unavailable.join(', ')}" unless unavailable.empty?
        patch = missing.to_h { |key| [key, source[key]] }
        @client.patch("/v1/betaAppReviewDetails/#{detail.fetch('id')}", data: {
          type: 'betaAppReviewDetails', id: detail.fetch('id'), attributes: patch})
      end
      verified = @client.get(path).fetch('data').fetch('attributes')
      raise 'Beta review contact write was not observed' if required.any? { |key| verified[key].to_s.strip.empty? }
      locales = @client.list("/v1/apps/#{@app}/betaAppLocalizations")
      locales.each do |locale|
        next unless locale.dig('attributes', 'feedbackEmail').to_s.strip.empty?
        @client.patch("/v1/betaAppLocalizations/#{locale.fetch('id')}", data: {
          type: 'betaAppLocalizations', id: locale.fetch('id'), attributes: {feedbackEmail: verified.fetch('contactEmail')}})
      end
      observed = @client.list("/v1/apps/#{@app}/betaAppLocalizations")
      raise 'Beta feedback email write was not observed' if observed.any? { |l| l.dig('attributes', 'feedbackEmail').to_s.strip.empty? }
    end

    # Configure only a new Alpha review submission. Reconciliation must not
    # retroactively activate historical approved builds or send manual notices.
    def ensure_automatic_beta_notification(build_id)
      raise 'Only Alpha may configure automatic beta notification' unless @train == 'alpha'
      detail = @client.get("/v1/builds/#{build_id}/buildBetaDetail").fetch('data')
      unless detail.is_a?(Hash) && detail.dig('attributes', 'externalBuildState') == 'READY_FOR_BETA_SUBMISSION'
        raise 'Beta review readiness changed before notification configuration; reconcile again'
      end
      detail_id = detail.fetch('id')
      raise 'Build beta detail identity is missing' unless detail_id.is_a?(String) && !detail_id.strip.empty?
      unless detail.dig('attributes', 'autoNotifyEnabled') == true
        @client.patch("/v1/buildBetaDetails/#{detail_id}", data: {
          type: 'buildBetaDetails', id: detail_id, attributes: {autoNotifyEnabled: true}})
      end
      observed = @client.get("/v1/builds/#{build_id}/buildBetaDetail").fetch('data')
      unless observed.is_a?(Hash) && observed['id'] == detail_id &&
          observed.dig('attributes', 'autoNotifyEnabled') == true &&
          observed.dig('attributes', 'externalBuildState') == 'READY_FOR_BETA_SUBMISSION'
        raise 'Automatic beta notification setting was not observed'
      end
    end

    def assign(found)
      raise 'Internal Alpha requires manual assignment' if @manifest.key?('internalAudiencePin')
      raise 'Only Alpha may be distributed through TestFlight' unless @train == 'alpha'
      id = found.fetch('id')
      locales = @client.list("/v1/builds/#{id}/betaBuildLocalizations")
      locale = locales.find { |l| l.dig('attributes', 'locale') == 'en-GB' }
      attrs = {whatsNew: @item.fetch('storeNotes')}
      if locale
        @client.patch("/v1/betaBuildLocalizations/#{locale['id']}", data: {type: 'betaBuildLocalizations', id: locale['id'], attributes: attrs})
      else
        @client.post('/v1/betaBuildLocalizations', data: {type: 'betaBuildLocalizations', attributes: attrs.merge(locale: 'en-GB'), relationships: {build: AppleRelease.relationship('builds', id)}})
      end
      groups = @client.list("/v1/apps/#{@app}/betaGroups?limit=200")
      targets = groups.select { |g| g.dig('attributes', 'name') == 'Public Alpha' && !g.dig('attributes', 'isInternalGroup') }
      raise 'Expected tester group is missing; do not move existing testers' if targets.empty?
      detail = @client.get("/v1/builds/#{id}/buildBetaDetail").fetch('data')
      state = detail.dig('attributes', 'externalBuildState')
      if @train == 'alpha' && %w[BETA_REJECTED INVALID_BINARY].include?(state)
        receipt('beta_rejected', found, betaState: state)
        raise 'Apple beta review rejected this build; inspect the review feedback before rebuilding'
      end
      if @train == 'alpha' && !%w[IN_BETA_TESTING READY_FOR_BETA_TESTING BETA_APPROVED].include?(state)
        if state == 'READY_FOR_BETA_SUBMISSION'
          query = URI.encode_www_form('filter[app]' => @app, 'filter[betaAppReviewSubmission.betaReviewState]' => 'WAITING_FOR_REVIEW,IN_REVIEW', 'limit' => 200)
          unless @client.list("/v1/builds?#{query}").empty?
            receipt('waiting_for_beta_review_slot', found, betaState: state)
            return
          end
          # Apple enforces six submissions/day. A 409/429 remains pending and
          # the reconciler retries; it must not be reported as public delivery.
          ensure_beta_description
          ensure_beta_review_information
          MacReviewNotes.new(client: @client, train: @train).ensure_beta if @surface == 'mac-store'
          ensure_automatic_beta_notification(id)
          begin
            @client.post('/v1/betaAppReviewSubmissions', data: {type: 'betaAppReviewSubmissions', relationships: {build: AppleRelease.relationship('builds', id)}})
          rescue IOSProfileBootstrap::ApiError => error
            raise unless [409, 429].include?(error.status)
            receipt('waiting_for_beta_review_slot', found, betaState: state)
            return
          end
        end
        receipt('beta_review_pending', found, betaState: state)
        return
      end
      targets.each do |group|
        assigned = @client.list("/v1/betaGroups/#{group['id']}/builds?limit=200")
        unless assigned.any? { |b| b['id'] == id }
          @client.post("/v1/betaGroups/#{group['id']}/relationships/builds", data: [{type: 'builds', id: id}])
        end
        verified = @client.list("/v1/betaGroups/#{group['id']}/builds?limit=200")
        raise 'Tester assignment was not observed' unless verified.any? { |b| b['id'] == id }
      end
      detail = @client.get("/v1/builds/#{id}/buildBetaDetail").fetch('data')
      state = detail.dig('attributes', 'externalBuildState')
      ready = %w[IN_BETA_TESTING READY_FOR_BETA_TESTING].include?(state)
      receipt(ready ? 'verified' : 'beta_processing', found, betaState: state,
        groups: targets.map { |g| g['id'] }, publicLinks: targets.map { |g| g.dig('attributes', 'publicLink') }.compact, expirationDate: found.dig('attributes', 'expirationDate'))
    end

    def observe_publication
      return unless @train == 'stable'
      platform = @surface == 'ios' ? 'IOS' : 'MAC_OS'
      version = @client.list("/v1/apps/#{@app}/appStoreVersions?limit=200").find do |entry|
        entry.dig('attributes','platform') == platform && entry.dig('attributes','versionString') == @item['version']
      end
      return unless version
      state = version.dig('attributes','appVersionState') || version.dig('attributes','appStoreState')
      public_version = %w[READY_FOR_SALE READY_FOR_DISTRIBUTION].include?(state)
      unless public_version || %w[WAITING_FOR_REVIEW IN_REVIEW ACCEPTED PENDING_APPLE_RELEASE PENDING_DEVELOPER_RELEASE
                                  PROCESSING_FOR_DISTRIBUTION PROCESSING_FOR_APP_STORE REJECTED METADATA_REJECTED].include?(state)
        puts "#{@surface} Store version #{@item['version']}: #{state}; no candidate receipt"
        return
      end
      attached = @client.get("/v1/appStoreVersions/#{version['id']}/build").fetch('data')
      number = attached&.dig('attributes', 'version')
      raise "Cannot verify build attached to #{@item['version']} (#{state})" unless attached&.fetch('id', nil) && number
      if number != @item.fetch('build')
        puts "#{@surface} #{@manifest.fetch('tag')}: build #{@item['build']} not attached; " \
          "Apple reports #{@item['version']} (#{number}): #{state}"
        return
      end
      puts "#{@surface} Stable #{@item['version']} (#{number}): #{state}"
      return unless public_version
      expected = build
      raise 'Public version does not match candidate build' unless attached['id'] == expected&.fetch('id')
      tag = "published-#{@surface}-v#{@item['version']}-b#{@item['build']}"
      return if system('gh','release','view',tag,'--repo',@repo, out: File::NULL, err: File::NULL)
      Dir.mktmpdir('apple-publication-') do |directory|
        path = File.join(directory,'publication.json')
        File.write(path, JSON.pretty_generate({surface:@surface,source:@manifest['source'],app:@app,
          version:@item['version'],build:@item['build'],state:state,observedAt:Time.now.utc.iso8601}) + "\n")
        raise 'Could not persist publication boundary' unless system('gh','release','create',tag,path,
          '--repo',@repo,'--target',@manifest['source'],'--latest=false','--title',tag,
          '--notes',"Observed public App Store availability for #{@surface}. Candidate #{@manifest['tag']}.")
      end
    end

    def submit
      raise 'Alpha must never enter App Store review' unless @train == 'stable'
      # The explicit approval is persisted by Publish Stable before Apple work.
      Dir.mktmpdir do |dir|
        raise 'Missing owner approval' unless system('gh','release','download',@manifest['tag'],'--repo',@repo,'--pattern','approval.json','--dir',dir)
        approval = JSON.parse(File.read(File.join(dir,'approval.json')))
        expected = Digest::SHA256.hexdigest(JSON.pretty_generate(@manifest) + "\n")
        # Node and Ruby format JSON identically for this manifest (two spaces).
        raise 'Approval hash or owner mismatch' unless approval['manifestHash'] == expected && approval['actor'] == @repo.split('/').first
      end
      found = build
      raise 'Stable binary has not processed' unless found&.dig('attributes', 'processingState') == 'VALID'
      platform = @surface == 'ios' ? 'IOS' : 'MAC_OS'
      versions = @client.list("/v1/apps/#{@app}/appStoreVersions?limit=200").select { |v| v.dig('attributes','platform') == platform }
      version = versions.find { |v| v.dig('attributes','versionString') == @item['version'] }
      unless version
        rejected = versions.find { |v| %w[PREPARE_FOR_SUBMISSION REJECTED DEVELOPER_REJECTED].include?(v.dig('attributes','appStoreState')) }
        version = if rejected
          @client.patch("/v1/appStoreVersions/#{rejected['id']}", data: {type:'appStoreVersions',id:rejected['id'],attributes:{versionString:@item['version'],releaseType:'AFTER_APPROVAL'}})['data']
        else
          @client.post('/v1/appStoreVersions', data:{type:'appStoreVersions',attributes:{platform:platform,versionString:@item['version'],releaseType:'AFTER_APPROVAL'},relationships:{app:AppleRelease.relationship('apps',@app)}})['data']
        end
      end
      id=version.fetch('id')
      if %w[WAITING_FOR_REVIEW IN_REVIEW READY_FOR_SALE READY_FOR_DISTRIBUTION].include?(version.dig('attributes','appStoreState'))
        attached=@client.get("/v1/appStoreVersions/#{id}/build").dig('data','id')
        raise 'Existing submission is a different candidate' unless attached == found['id']
        puts "#{@surface}: existing submission #{version.dig('attributes','appStoreState')}"
        return
      end
      MacReviewNotes.new(client: @client, train: @train).ensure_stable(id) if @surface == 'mac-store'
      @client.patch("/v1/appStoreVersions/#{id}", data:{type:'appStoreVersions',id:id,attributes:{releaseType:'AFTER_APPROVAL'},relationships:{build:AppleRelease.relationship('builds',found['id'])}})
      locales=@client.list("/v1/appStoreVersions/#{id}/appStoreVersionLocalizations")
      raise 'App Store localisation missing' if locales.empty?
      # Apple rejects whatsNew (409) until a version of the app has been released.
      released_states = %w[READY_FOR_SALE READY_FOR_DISTRIBUTION PROCESSING_FOR_DISTRIBUTION
        REPLACED_WITH_NEW_VERSION REMOVED_FROM_SALE DEVELOPER_REMOVED_FROM_SALE]
      first_release = versions.none? { |v| released_states.include?(v.dig('attributes','appStoreState')) }
      locales.each do |locale|
        break if first_release
        # Notes are reviewed English copy. Do not silently overwrite translations.
        next unless locale.dig('attributes','locale').start_with?('en')
        @client.patch("/v1/appStoreVersionLocalizations/#{locale['id']}", data:{type:'appStoreVersionLocalizations',id:locale['id'],attributes:{whatsNew:@item['storeNotes']}})
      end
      submissions=@client.list("/v1/apps/#{@app}/reviewSubmissions?limit=200")
      active=submissions.select do |r|
        r.dig('attributes','platform') == platform &&
          %w[READY_FOR_REVIEW UNRESOLVED_ISSUES].include?(r.dig('attributes','state'))
      end
      raise 'Multiple active review submissions require owner reconciliation' if active.length > 1
      review=active.first
      review ||= @client.post('/v1/reviewSubmissions',data:{type:'reviewSubmissions',attributes:{platform:platform},relationships:{app:AppleRelease.relationship('apps',@app)}})['data']
      items=@client.list("/v1/reviewSubmissions/#{review['id']}/items?include=appStoreVersion")
      raise 'Existing review contains another submission item' if items.any? { |i| i.dig('relationships','appStoreVersion','data','id') != id }
      raise 'Existing review contains duplicate version items' if items.length > 1
      if items.empty?
        raise 'Unresolved review has no matching item to resubmit' if review.dig('attributes','state') == 'UNRESOLVED_ISSUES'
        @client.post('/v1/reviewSubmissionItems',data:{type:'reviewSubmissionItems',relationships:{reviewSubmission:AppleRelease.relationship('reviewSubmissions',review['id']),appStoreVersion:AppleRelease.relationship('appStoreVersions',id)}})
      else
        item=items.first
        # Owner approval above covers the corrected candidate and review fixes.
        # Reuse Apple's rejected item; never remove unrelated review content.
        if item.dig('attributes','state') == 'REJECTED'
          path="/v1/reviewSubmissionItems/#{item.fetch('id')}"
          @client.patch(path,data:{type:'reviewSubmissionItems',id:item['id'],attributes:{resolved:true}})
          item=@client.get(path).fetch('data')
        end
        raise 'Existing submission item is not ready for review' unless item.dig('attributes','state') == 'READY_FOR_REVIEW'
      end
      @client.patch("/v1/reviewSubmissions/#{review['id']}",data:{type:'reviewSubmissions',id:review['id'],attributes:{submitted:true}})
      observed=@client.get("/v1/reviewSubmissions/#{review['id']}").dig('data','attributes','state')
      raise "Review submission not observed: #{observed}" unless %w[WAITING_FOR_REVIEW IN_REVIEW COMPLETE].include?(observed)
      puts "#{@surface}: #{observed}; releaseType AFTER_APPROVAL; public availability remains pending"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  command, path, surface = ARGV
  manifest = JSON.parse(File.read(path))
  delivery = AppleRelease::Delivery.new(client: AppleRelease::Client.new, manifest: manifest, surface: surface)
  case command
  when 'distribute' then delivery.distribute
  when 'reconcile' then delivery.distribute(wait_seconds: 0)
  when 'check-internal-audience' then delivery.internal_audience.check!
  when 'upload-status'
    existing = delivery.build
    if existing && %w[INVALID FAILED].include?(existing.dig('attributes','processingState'))
      abort 'Existing Apple upload failed; allocate a new attempt instead of uploading duplicate build numbers'
    end
    # Re-uploading a frozen binary Apple already rejected fails the same way.
    upload = delivery.failed_upload unless existing
    begin
      delivery.reject_failed_upload!(upload) if upload
    rescue RuntimeError => error
      abort error.message
    end
    File.open(ENV.fetch('GITHUB_OUTPUT'), 'a') { |file| file.puts("skip_upload=#{!existing.nil?}") }
  when 'observe' then delivery.observe_publication
  when 'submit' then delivery.submit
  else abort 'Usage: release-apple.rb distribute|reconcile|submit manifest.json ios|mac-store'
  end
end
