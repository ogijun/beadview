# frozen_string_literal: true

require "time"
require_relative "file_cache"

module Beadview
  # bd history は1件0.25秒かかるので、bead の updated_at が変わったときだけ読み直す。
  # メモリには持たず、毎回ファイルを読み書きする（リポジトリごとに1ファイル）
  class HistoryCache < FileCache
    def since(repo_path:, id:, updated_at:)
      path = file_for(repo_path)
      entries = load(path)
      hit = entries[id]
      return parse(hit["since"]) if hit && hit["updated_at"] == updated_at

      value = yield
      entries[id] = { "updated_at" => updated_at, "since" => value&.iso8601(3) }
      save(path, entries)
      value
    end

    # --no-cache 用。保存せず毎回読む
    NONE = Object.new
    def NONE.since(repo_path:, id:, updated_at:) = yield

    private

    def parse(value)
      value && Time.iso8601(value)
    end
  end
end
