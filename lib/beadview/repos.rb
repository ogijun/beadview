# frozen_string_literal: true

module Beadview
  Repo = Data.define(:name, :path)

  # 利用者が直せる誤り。スタックトレースではなく一行で伝える
  class UsageError < StandardError; end

  module Repos
    module_function

    # .beads/ ディレクトリを持つものだけ。symlink と git worktree による重複は本体に寄せて除く
    def from_paths(paths:)
      paths
        .select { beads?(_1) }
        .map { main_repo(File.realpath(_1)) }
        .uniq
        .map { Repo.new(name: File.basename(_1), path: _1) }
        .sort_by(&:name)
    end

    def beads?(path) = File.directory?(File.join(path, ".beads"))

    # worktree の .git は「gitdir: <本体>/.git/worktrees/<名前>」と書かれたファイル。
    # 本体に .beads/ が無ければ、見失わないよう worktree のまま扱う
    def main_repo(path)
      dot_git = File.join(path, ".git")
      return path unless File.file?(dot_git)

      main = File.read(dot_git, encoding: Encoding::UTF_8)[%r{\Agitdir: (.+)/\.git/worktrees/[^/]+\s*\z}, 1]
      return path unless main

      main = File.expand_path(main, path)
      beads?(main) ? File.realpath(main) : path
    end

    def ghq_paths(runner:)
      stdout, _stderr, ok = begin
        runner.call(["ghq", "list", "-p"])
      rescue Errno::ENOENT
        raise UsageError, "ghq が見つかりません（beads を持つリポジトリを ghq list -p で探します）"
      end
      return [] unless ok

      stdout.lines.map(&:strip).reject(&:empty?)
    end
  end
end
