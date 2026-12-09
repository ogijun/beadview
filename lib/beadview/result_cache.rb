# frozen_string_literal: true

require_relative "file_cache"

module Beadview
  class ResultCache < FileCache
    BD_TTL = 600
    GH_TTL = 300
    MANIFEST = ".beads/embeddeddolt/*/.dolt/noms/manifest"

    NONE = Object.new
    def NONE.beads(repo_path, now) = yield
    def NONE.pulls(repo_path, now) = yield

    def beads(repo_path, now)
      key = manifest_digest(repo_path)
      return yield unless key

      path = file_for(repo_path, "bd-")
      entry = fresh_entry(path, now, BD_TTL)
      return entry["value"] if entry && entry["key"] == key && entry["value"].size == 3

      value = yield
      # 一部が失敗した（nil）結果と、読み取りの途中で DB が変わった結果は保存しない
      save(path, { "at" => now.to_f, "key" => key, "value" => value }) if !value.include?(nil) && key == manifest_digest(repo_path)
      value
    end

    # bead に PR 番号が書き足されたら引き直せるよう、bd と同じ manifest もキーに含める
    def pulls(repo_path, now)
      key = manifest_digest(repo_path)
      path = file_for(repo_path, "gh-")
      entry = fresh_entry(path, now, GH_TTL)
      if entry && entry["key"] == key
        return entry["value"].to_h do |number, state|
          [number, PullRequest.new(number: number, state: state.to_sym)]
        end
      end

      value = yield
      save(path, { "at" => now.to_f, "key" => key, "value" => value.map { |number, pr| [number, pr.state.to_s] } })
      value
    end

    private

    def fresh_entry(path, now, ttl)
      entry = load(path)
      at = entry["at"]
      entry if at.is_a?(Numeric) && now.to_f >= at && now.to_f - at < ttl && entry["value"].is_a?(Array)
    end

    def manifest_digest(repo_path)
      manifests = Dir.glob(MANIFEST, base: repo_path)
      return unless manifests.one?

      Digest::SHA256.file(File.join(repo_path, manifests.first)).hexdigest
    rescue SystemCallError
      nil
    end
  end
end
