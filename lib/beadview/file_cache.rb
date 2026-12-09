# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module Beadview
  class FileCache
    def self.default_dir
      File.join(File.expand_path(ENV.fetch("XDG_CACHE_HOME", "~/.cache")), "beadview")
    end

    def initialize(dir: self.class.default_dir)
      @dir = dir
    end

    private

    def file_for(repo_path, prefix = "")
      File.join(@dir, "#{prefix}#{Digest::SHA256.hexdigest(repo_path)[0, 16]}.json")
    end

    def load(path)
      data = JSON.parse(File.read(path, encoding: Encoding::UTF_8))
      data.is_a?(Hash) ? data : {}
    rescue SystemCallError, JSON::ParserError, EncodingError
      {}
    end

    # 書けなくても表示は続ける
    def save(path, entries)
      FileUtils.mkdir_p(@dir)
      tmp = "#{path}.#{Process.pid}.#{Thread.current.object_id}.tmp"
      File.write(tmp, JSON.generate(entries))
      File.rename(tmp, path)
    rescue SystemCallError, JSON::JSONError # 不正なバイト列を含む結果は書けない
      nil
    end
  end
end
