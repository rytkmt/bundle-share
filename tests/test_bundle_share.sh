#!/usr/bin/env bash
#
# bundle-share の最小のテスト。gem の取得やネットワークは使わず、偽の bundle で動かす。
#   使い方: tests/test_bundle_share.sh
#   前提: Linux（GNU の cp、stat、find）、git、ruby（Bundler の設定の読み取りに使う）
#
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ruby の場所は、HOME を差し替える前に決めておく（rbenv などは HOME の下を見るため）
real_ruby=$(command -v ruby) || { echo "ruby が必要"; exit 1; }
real_ruby_dir=$(dirname "$(cd "$(dirname "$real_ruby")" && pwd)/$(basename "$real_ruby")")
if [ -n "${RBENV_ROOT:-}" ] || [ -d "$HOME/.rbenv" ]; then
  export RBENV_ROOT="${RBENV_ROOT:-$HOME/.rbenv}"
fi

export HOME="$tmp/home"
export XDG_CACHE_HOME="$tmp/cache"
mkdir -p "$HOME" "$tmp/fakebin"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset BUNDLE_PATH BUNDLE_CLEAN BUNDLE_GEMFILE BUNDLE_APP_CONFIG

# 偽の bundle:
#   install / update: FAKE_GEMS（空白区切り。既定 foo-1.0）の gem を vendor/bundle に作り、それ以外を外す（BUNDLE_CLEAN の clean の代わり）。
#                     FAKE_FAIL=1 なら、途中の gem を作ってから失敗する
cat > "$tmp/fakebin/bundle" <<'EOF'
#!/usr/bin/env bash
echo "fake-bundle $* (ACTIVE=${BUNDLE_SHARE_ACTIVE:-})" >> "$FAKE_BUNDLE_LOG"
base=vendor/bundle/ruby/3.4.0
case "${1:-}" in
  install|update)
    mkdir -p "$base/gems" "$base/specifications"
    if [ -n "${FAKE_FAIL:-}" ]; then
      mkdir -p "$base/gems/broken-0.1"; echo partial > "$base/gems/broken-0.1/half.rb"; exit 1
    fi
    keep=" ${FAKE_GEMS:-foo-1.0} "
    for g in $keep; do
      mkdir -p "$base/gems/$g/lib"
      [ -e "$base/gems/$g/lib/main.rb" ] || echo "puts :$g" > "$base/gems/$g/lib/main.rb"
      [ -e "$base/specifications/$g.gemspec" ] || echo "# $g" > "$base/specifications/$g.gemspec"
    done
    for d in "$base"/gems/*/; do
      n=$(basename "$d")
      case "$keep" in *" $n "*) ;; *) rm -rf "$d" "$base/specifications/$n.gemspec" ;; esac
    done
    ;;
esac
exit 0
EOF
chmod +x "$tmp/fakebin/bundle"
export FAKE_BUNDLE_LOG="$tmp/bundle.log"
: > "$FAKE_BUNDLE_LOG"
export PATH="$tmp/fakebin:$real_ruby_dir:$PATH"

pass=0; fail=0
check() {  # check <説明> <コマンド...>
  local desc="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   - $desc"; else fail=$((fail + 1)); echo "FAIL - $desc"; fi
}
# 出力に、決まった文字列が含まれるか: has <文字列> <コマンド...>
has() { local want="$1"; shift; "$@" 2>&1 | grep -qF -- "$want"; }

bs() { "$here/bundle-share" "$@"; }

# Bundler の設定（vendor/bundle、clean あり）を置いたプロジェクトを作る: mkproj <ディレクトリ>
bundle_config() { mkdir -p "$1/.bundle"; printf -- '---\nBUNDLE_PATH: "vendor/bundle"\nBUNDLE_CLEAN: "true"\n' > "$1/.bundle/config"; }
mkproj() {
  mkdir -p "$1"
  ( cd "$1" && git init -q . && echo "source 'https://rubygems.org'" > Gemfile && git add Gemfile && git commit -q -m init )
  bundle_config "$1"
}

proj="$tmp/proj"
mkproj "$proj"
( cd "$proj" && git worktree add -q "$tmp/proj2" -b second )
bundle_config "$tmp/proj2"
cache=$(cd "$proj" && bs cache-dir)
gem_path=ruby/3.4.0/gems

# 1. キャッシュの名前
check "worktree は、本体と同じキャッシュを使う" test "$(cd "$tmp/proj2" && bs cache-dir)" = "$cache"
other="$tmp/other/proj"
mkproj "$other"
check "同じ名前の別のリポジトリは、別のキャッシュを使う" test "$(cd "$other" && bs cache-dir)" != "$cache"
# origin のある、別々のディレクトリへの clone
mkdir -p "$tmp/c1/app" "$tmp/c2/app" "$tmp/c3/app" "$tmp/c4/app"
( cd "$tmp/c1/app" && git init -q . && git remote add origin https://user:secret@example.com/owner/app.git )
( cd "$tmp/c2/app" && git init -q . && git remote add origin git@example.com:owner/app )
( cd "$tmp/c3/app" && git init -q . && git remote add origin https://example.com/other/app.git )
( cd "$tmp/c4/app" && git init -q . && git remote add origin ssh://git@example.com/owner/app.git/ )
check "同じ origin の別々の clone（HTTPS と SSH）は、同じキャッシュを使う" test "$(cd "$tmp/c1/app" && bs cache-dir)" = "$(cd "$tmp/c2/app" && bs cache-dir)"
check "ssh:// 形式の URL も、同じキャッシュになる" test "$(cd "$tmp/c1/app" && bs cache-dir)" = "$(cd "$tmp/c4/app" && bs cache-dir)"
check "origin のオーナーが違えば、別のキャッシュを使う" test "$(cd "$tmp/c1/app" && bs cache-dir)" != "$(cd "$tmp/c3/app" && bs cache-dir)"
check "キャッシュの名前に、URL の認証情報を含めない" bash -c "! (cd '$tmp/c1/app' && '$here/bundle-share' cache-dir) | grep -q secret"
mkdir -p "$tmp/c5/app" "$tmp/c6/app"
( cd "$tmp/c5/app" && git init -q . && git remote add origin https://Example.COM/owner/app )
( cd "$tmp/c6/app" && git init -q . && git config url."https://example.com/".insteadOf "ex:" && git remote add origin ex:owner/app.git )
check "ホスト名の大文字と小文字は区別しない" test "$(cd "$tmp/c1/app" && bs cache-dir)" = "$(cd "$tmp/c5/app" && bs cache-dir)"
check "url.insteadOf の別名で clone しても、同じキャッシュになる" test "$(cd "$tmp/c1/app" && bs cache-dir)" = "$(cd "$tmp/c6/app" && bs cache-dir)"
( cd "$tmp/c1/app" && git worktree add -q "$tmp/c1/app-wt" -b wt 2>/dev/null || { git commit -q --allow-empty -m init && git worktree add -q "$tmp/c1/app-wt" -b wt; } )
check "origin のあるリポジトリの worktree も、同じキャッシュを使う" test "$(cd "$tmp/c1/app" && bs cache-dir)" = "$(cd "$tmp/c1/app-wt" && bs cache-dir)"

# 2. install / seed / clean
( cd "$proj" && FAKE_GEMS="foo-1.0 bar-1.0" bs install >/dev/null 2>&1 )
check "install で vendor/bundle に gem ができる" test -f "$proj/vendor/bundle/$gem_path/foo-1.0/lib/main.rb"
check "install でキャッシュに反映される（同じ inode）" test "$proj/vendor/bundle/$gem_path/foo-1.0/lib/main.rb" -ef "$cache/$gem_path/foo-1.0/lib/main.rb"
check "install で、偽の bundle に BUNDLE_SHARE_ACTIVE が渡る" grep -q 'ACTIVE=1' "$FAKE_BUNDLE_LOG"

( cd "$tmp/proj2" && bs seed >/dev/null 2>&1 )
check "seed で、2つ目の worktree に、キャッシュの gem が複製される（同じ inode）" test "$tmp/proj2/vendor/bundle/$gem_path/bar-1.0/lib/main.rb" -ef "$cache/$gem_path/bar-1.0/lib/main.rb"
check "seed は、既にある vendor/bundle を上書きしない" has "は既にあるため、seed を省略" bash -c "cd '$tmp/proj2' && '$here/bundle-share' seed"
( cd "$tmp/proj2" && FAKE_GEMS="foo-1.0" bs install >/dev/null 2>&1 )
check "clean で、その worktree の Gemfile.lock にない gem が外れる" test ! -e "$tmp/proj2/vendor/bundle/$gem_path/bar-1.0"
check "clean で外れても、キャッシュの実体は残る" test -f "$cache/$gem_path/bar-1.0/lib/main.rb"
check "clean で外れても、ほかの worktree の gem は残る" test -f "$proj/vendor/bundle/$gem_path/bar-1.0/lib/main.rb"

# 3. sync
( cd "$tmp/proj2" && FAKE_GEMS="foo-1.0 baz-2.0" BUNDLE_SHARE_ACTIVE=1 bundle install >/dev/null 2>&1 )
check "sync の前は、新しい gem がキャッシュにない" test ! -e "$cache/$gem_path/baz-2.0"
( cd "$tmp/proj2" && bs sync >/dev/null 2>&1 )
check "sync で、新しい gem がキャッシュに入る（同じ inode）" test "$tmp/proj2/vendor/bundle/$gem_path/baz-2.0/lib/main.rb" -ef "$cache/$gem_path/baz-2.0/lib/main.rb"

# 4. 失敗した bundle は、キャッシュへ入れない
( cd "$tmp/proj2" && FAKE_FAIL=1 bs install >/dev/null 2>&1 )
check "bundle が失敗したら、途中の gem をキャッシュへ入れない" test ! -e "$cache/$gem_path/broken-0.1"
check "bundle の失敗は、終了コードで伝わる" bash -c "cd '$tmp/proj2' && ! FAKE_FAIL=1 '$here/bundle-share' install >/dev/null 2>&1"
rm -rf "$tmp/proj2/vendor/bundle/$gem_path/broken-0.1"

# 5. 共有しない条件
noclean="$tmp/noclean"
mkproj "$noclean"
printf -- '---\nBUNDLE_PATH: "vendor/bundle"\n' > "$noclean/.bundle/config"
check "BUNDLE_CLEAN が true でなければ、seed を省略する" has "BUNDLE_CLEAN が true でない" bash -c "cd '$noclean' && '$here/bundle-share' seed"
otherpath="$tmp/otherpath"
mkproj "$otherpath"
printf -- '---\nBUNDLE_PATH: "/opt/vendor/bundle2"\nBUNDLE_CLEAN: "true"\n' > "$otherpath/.bundle/config"
check "path 設定が vendor/bundle でなければ、seed を省略する" has "path 設定が vendor/bundle でない" bash -c "cd '$otherpath' && '$here/bundle-share' seed"
# 有効な値は Bundler 自身に読ませる（ローカルの .bundle/config は、環境変数より優先される。Bundler の仕様）
check "path は、Bundler が実際に使う値で判定する（ローカルの設定が環境変数より優先）" has "-> vendor/bundle" bash -c "cd '$tmp/proj2' && rm -rf vendor/bundle && BUNDLE_PATH=/elsewhere '$here/bundle-share' seed"

# 6. prune
check "使用中の gem は、prune の対象にならない" has "対象 0 件" bash -c "cd '$proj' && '$here/bundle-share' prune -n --days 0"
rm -rf "$proj/vendor/bundle" "$tmp/proj2/vendor/bundle"
check "猶予期間内（既定 14 日）は、使われなくなっても消さない" has "対象 0 件" bash -c "cd '$proj' && '$here/bundle-share' prune -n"
check "猶予を 08 と書いても（8 進数と誤読せず）、猶予期間内は消さない" has "対象 0 件" bash -c "cd '$proj' && '$here/bundle-share' prune -n --days 08"
check "猶予 0 日で、使われなくなった gem が対象になる" has "gems/foo-1.0" bash -c "cd '$proj' && '$here/bundle-share' prune -n --days 0"
check "-n では、まだ消えていない" test -d "$cache/$gem_path/foo-1.0"
outside="$tmp/outside"
mkdir -p "$outside/gems/victim-1.0"
echo keep > "$outside/gems/victim-1.0/file"
ln -s "$outside" "$cache/ruby/9.9.9"
( cd "$proj" && bs prune --days 0 >/dev/null 2>&1 )
check "prune で、使われなくなった gem が消える" test ! -d "$cache/$gem_path/foo-1.0"
check "prune で、対応する gemspec も消える" test ! -e "$cache/ruby/3.4.0/specifications/foo-1.0.gemspec"
check "prune は、symlink の先（キャッシュの外）を消さない" test -f "$outside/gems/victim-1.0/file"
check "prune は、整数でない日数を拒否する" has "日数は整数（9 桁まで）で指定する" bash -c "cd '$proj' && '$here/bundle-share' prune --days abc"
check "prune は、桁の多すぎる日数を拒否する" has "日数は整数（9 桁まで）で指定する" bash -c "cd '$proj' && '$here/bundle-share' prune --days 99999999999999999999"

# 6b. 孤児になったキャッシュ（リポジトリの移動・削除）
orphan="$XDG_CACHE_HOME/bundle-cache/gone-123"
mkdir -p "$orphan/ruby/3.4.0/gems/old-1.0"
echo x > "$orphan/ruby/3.4.0/gems/old-1.0/a.rb"
check "猶予期間内の孤児のキャッシュは、消さない" bash -c "cd '$proj' && ! '$here/bundle-share' prune -n 2>&1 | grep -q 'gone-123'"
( cd "$proj" && bs prune --days 0 >/dev/null 2>&1 )
check "どこからも使われていない孤児のキャッシュは、prune で消える" test ! -e "$orphan"
check "使用中のリポジトリのキャッシュは、孤児とみなさない" bash -c "cd '$proj' && FAKE_GEMS=foo-1.0 '$here/bundle-share' install >/dev/null 2>&1 && cd '$other' && '$here/bundle-share' prune --days 0 >/dev/null 2>&1 && test -d '$cache/$gem_path/foo-1.0'"

# 7. ロック
key=$(basename "$cache")
lock="$XDG_CACHE_HOME/bundle-cache/.state/$key.lock"
mkdir -p "$lock/junk"
touch -d '3 hours ago' "$lock"
rm -rf "$proj/vendor/bundle"
check "外せない古いロックがあっても、seed は固まらず失敗で終わる" bash -c "cd '$proj' && timeout 20 '$here/bundle-share' seed >/dev/null 2>&1; [ \$? -eq 1 ]"
check "外せない古いロックのときは、理由を表示する" has "ロックが取れない" bash -c "cd '$proj' && timeout 20 '$here/bundle-share' seed"
rm -rf "$lock"

# 8. ラッパー（bundle）: install は bundle-share 経由、それ以外は素通し
wrap() { PATH="$here:$PATH" bundle "$@"; }
check "ラッパー: bundle install は bundle-share 経由になる" has "bundle-share: " bash -c "cd '$proj' && PATH='$here:$PATH' bundle install"
: > "$FAKE_BUNDLE_LOG"
( cd "$proj" && wrap exec true >/dev/null 2>&1 )
check "ラッパー: bundle exec は素通し（bundle-share を通らない）" grep -qF 'fake-bundle exec true (ACTIVE=)' "$FAKE_BUNDLE_LOG"
: > "$FAKE_BUNDLE_LOG"
( cd "$proj" && BUNDLE_SHARE_DISABLE=1 wrap install >/dev/null 2>&1 )
check "ラッパー: BUNDLE_SHARE_DISABLE で素通し" grep -qF 'fake-bundle install (ACTIVE=)' "$FAKE_BUNDLE_LOG"
mkdir -p "$tmp/nogem"
: > "$FAKE_BUNDLE_LOG"
( cd "$tmp/nogem" && wrap install >/dev/null 2>&1 )
check "ラッパー: Gemfile がないディレクトリでは、本物の bundle をそのまま実行する" grep -qF 'fake-bundle install (ACTIVE=)' "$FAKE_BUNDLE_LOG"

# 9. 名前の無害化と権限
weird="$tmp/we ird;name"
mkproj "$weird"
check "リポジトリ名の空白と ; は _ になる" bash -c "case \"\$(cd '$weird' && '$here/bundle-share' cache-dir)\" in */bundle-cache/we_ird_name-[0-9]*) exit 0 ;; *) exit 1 ;; esac"
dotted="$tmp/.hidden"
mkproj "$dotted"
check ". で始まる名前には _ が前に付く" bash -c "case \"\$(cd '$dotted' && '$here/bundle-share' cache-dir)\" in */bundle-cache/_.hidden-[0-9]*) exit 0 ;; *) exit 1 ;; esac"
check "キャッシュの置き場の権限は 700" test "$(stat -c %a "$XDG_CACHE_HOME/bundle-cache")" = 700
chmod 755 "$XDG_CACHE_HOME/bundle-cache"
( cd "$proj" && bs sync >/dev/null 2>&1 )
check "既存のキャッシュの置き場が 755 でも、700 に直す" test "$(stat -c %a "$XDG_CACHE_HOME/bundle-cache")" = 700
linked="$tmp/linkedcache"
mkdir -p "$linked/real"
ln -s "$linked/real" "$linked/bundle-cache"
check "キャッシュの置き場が symlink なら、共有しない" has "自分の所有でないか、symlink である" bash -c "cd '$proj' && XDG_CACHE_HOME='$linked' '$here/bundle-share' sync"
check "BUNDLE_GEMFILE が別の Gemfile を指すなら、共有しない" has "BUNDLE_GEMFILE が、カレントディレクトリの Gemfile でない" bash -c "cd '$proj' && BUNDLE_GEMFILE='$other/Gemfile' '$here/bundle-share' sync"
check "BUNDLE_GEMFILE がカレントディレクトリの Gemfile なら、共有する" has "sync vendor/bundle" bash -c "cd '$proj' && BUNDLE_GEMFILE='$proj/Gemfile' '$here/bundle-share' sync"

# 10. 別のファイルシステム（tmpfs がある場合）では、共有せず、省略する
if [ -d /dev/shm ] && [ -w /dev/shm ] && [ "$(stat -c %d /dev/shm)" != "$(stat -c %d "$tmp")" ]; then
  shm="/dev/shm/bundle-share-test-$$"
  rm -rf "$proj/vendor/bundle"
  check "別のファイルシステムでは seed を省略する" has "キャッシュと別のファイルシステムである" bash -c "cd '$proj' && XDG_CACHE_HOME='$shm' '$here/bundle-share' seed"
  rm -rf "$shm"
else
  echo "skip - 別のファイルシステムのテスト（/dev/shm が使えない）"
fi

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
