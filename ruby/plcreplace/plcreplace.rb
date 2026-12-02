#!/usr/bin/env ruby
# https://github.com/SenzdettaCore/gitpusher_actions

# Copyright (C) 2026 Senzdetta (https://github.com/Senzdetta)
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published
# by the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

require "find"

ROOT = File.expand_path(ENV.fetch("__root_project__")).freeze
RULES = File.join(ROOT, ".action", "config", "plcreplace.iniplc").freeze

CONTENT_PATTERN = /<--\*\{([^{}\s]+)\}\*-->/.freeze
NAME_PATTERN = /__%\{([^{}\s\/]+)\}%__/.freeze
WARN_PATTERN = /<--%\[\[(.*?)\]\]%-->/.freeze

RULE_SECTIONS = %w[content folder file].freeze
SECTIONS = (RULE_SECTIONS + ["ignore"]).freeze
RULE_PATTERN = /\Aplc:\s*(?<plc>"[^"]*"|'[^']*'|[^&]+?)\s*&\s*from:\s*(?<from>"[^"]*"|'[^']*'|.+?)\s*->\s*(?<value>.+)\z/.freeze
IGNORE_PATTERN = /\A(?<kind>file|folder):\s*(?<path>.+)\z/.freeze

def fail_with(fmt, *args)
    printf(
        $stderr,
        "\x1b[1;31m[!] \x1b[0m" + fmt + "\n",
        *args,
    )
    exit(1)
end

def valid_name?(value)
    ! (
        value.include?("/") ||
        value.include?("\0") ||
        value == "." ||
        value == ".."
    )
end

def unquote(token, path, num)
    t = token.strip

    if t.start_with?('"', "'") then
        q = t[0]

        if t.length < 2 || ! t.end_with?(q) then
            fail_with(
                "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0munbalanced quote \x1b[0;36m%s\x1b[0m",
                path, num, t,
            )
        end

        return t[1..-2]
    end

    t
end

def parse_config(path)
    rules = RULE_SECTIONS.to_h { |s| [s, {}] }
    ignore_dirs = %w[.git]
    ignore_files = []

    return [
        rules, ignore_dirs, ignore_files,
    ] if ! File.exist?(path)

    current = nil

    File.readlines(
        path, chomp: true,
    ).each_with_index do |raw, idx|
        line = raw.strip
        num = idx + 1

        next if line.empty? || line.start_with?("#")

        if (m = line.match(/\A\[(.+)\]\z/)) then
            current = m[1].strip

            if ! SECTIONS.include?(current) then
                fail_with(
                    "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0munknown section \x1b[1;90m[\x1b[0;36m%s\x1b[1;90m]\x1b[0m",
                    path, num, current,
                )
            end

            next
        end

        if current.nil? then
            fail_with(
                "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0mline outside of a section!",
                path, num,
            )
        end

        if current == "ignore" then
            m = line.match(IGNORE_PATTERN)

            if m.nil? then
                fail_with(
                    "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0minvalid line, expected \x1b[0;36m<file|folder>: <path>\x1b[0m",
                    path, num,
                )
            end

            value = unquote(m[:path], path, num).sub(%r{\A\./}, "").sub(%r{/+\z}, "")

            if value.empty? then
                fail_with(
                    "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0mignore path must not be empty!",
                    path, num,
                )
            end

            (
                m[:kind] == "folder" ?
                    ignore_dirs :
                    ignore_files
            ).push(value)
            next
        end

        m = line.match(RULE_PATTERN)

        if m.nil? then
            fail_with(
                "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0minvalid line, expected \x1b[0;36mplc: 'key' & from: <path|*> -> 'value'\x1b[0m",
                path, num,
            )
        end

        plc = unquote(m[:plc], path, num)
        from = unquote(
            m[:from], path, num,
        ).sub(%r{\A\./}, "").sub(%r{/+\z}, "")
        value = unquote(m[:value], path, num)

        if plc.empty? || from.empty? || value.empty? then
            fail_with(
                "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0mplc, from, and value must not be empty!",
                path, num,
            )
        end

        if current != "content" && ! valid_name?(value) then
            fail_with(
                "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0minvalid name value, must not contain \x1b[0;32m/ \x1b[0mand cannot be \x1b[0;32m. \x1b[0mor \x1b[0;32m..\x1b[0m",
                path, num,
            )
        end

        if rules[current].key?([from, plc]) then
            fail_with(
                "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0mduplicate rule \x1b[0;32m%s \x1b[1;90m/ \x1b[0;32m%s\x1b[0m",
                path, num, plc, from,
            )
        end

        rules[current][[from, plc]] = {
            value: value, line: num, used: false,
        }
    end

    [rules, ignore_dirs, ignore_files]
end

def lookup(rules, section, rel, key)
    rule = rules[section][[rel, key]] || rules[section][["*", key]]
    return nil if rule.nil?

    rule[:used] = true
    rule[:value]
end

def announce(kind, key, where, value)
    printf(
        "\x1b[1;34m[*] \x1b[0mplcreplace (auto): \x1b[1;90m(\x1b[0;32m%s\x1b[1;90m)\x1b[0m: \x1b[0;32m%s \x1b[0mfrom \x1b[0;32m%s \x1b[1;90m-> \x1b[0;32m%s\x1b[0m\n",
        kind, key, where, value,
    )
end

def ask(kind, key, where)
    printf(
        "\x1b[0mplcreplace \x1b[1;90m(\x1b[0;32m%s\x1b[1;90m)\x1b[0m: \x1b[0;32m%s \x1b[0mfrom \x1b[0;32m%s \x1b[1;90m>\x1b[0m ",
        kind, key, where,
    )
    $stdout.flush

    input = $stdin.gets

    if input.nil? then
        printf("\n")
        fail_with(
            "Input: stdin closed, no files were changed!",
        )
    end

    input.chomp
end

def final_path(rel, map)
    cur = []

    rel.split("/").map do |part|
        cur.push(part)
        orig = cur.join("/")
        map.key?(orig) ? File.basename(map[orig]) : part
    end.join("/")
end

if ! Dir.exist?(ROOT) then
    fail_with(
        "Root: \x1b[0;32m%s \x1b[0mnot found!",
        ROOT,
    )
end

rules, ignore_dirs, ignore_files = parse_config(RULES)

files = []
named = []

Find.find(ROOT) do |path|
    rel = path.delete_prefix(ROOT).delete_prefix("/")
    next if rel.empty?
    next if File.symlink?(path)

    if File.directory?(path) then
        Find.prune if ignore_dirs.include?(rel)
        named.push(
            [rel, true],
        ) if File.basename(rel).match?(NAME_PATTERN)
        next
    end

    next if ! File.file?(path)
    next if ignore_files.include?(rel)

    named.push(
        [rel, false],
    ) if File.basename(rel).match?(NAME_PATTERN)
    files.push(rel)
end

found = []
warnings = []

files.sort.each do |rel|
    data = File.binread(File.join(ROOT, rel))
    next if data.include?("\0")

    text = data.force_encoding(Encoding::UTF_8)
    next if ! text.valid_encoding?

    text.each_line.with_index(1) do |line, num|
        line.scan(WARN_PATTERN) do |m|
            warnings.push([rel, num, m[0].strip])
        end
    end

    keys = text.scan(CONTENT_PATTERN).flatten.uniq
    next if keys.empty?

    found.push([rel, text, keys])
end

renames = []

if found.empty? && named.empty? then
    printf(
        "\x1b[1;34m[*] \x1b[0mNo placeholders found\x1b[0m\n",
    )
else
    content_changes = []

    begin
        found.each do |rel, text, keys|
            answers = {}

            keys.each do |key|
                auto = lookup(rules, "content", rel, key)

                if auto then
                    announce("content", key, rel, auto)
                    answers[key] = auto
                    next
                end

                input = ask("content", key, rel)
                next if input.empty?

                answers[key] = input
            end

            next if answers.empty?

            count = 0

            result = text.gsub(CONTENT_PATTERN) do
                key = $1

                if answers.key?(key) then
                    count += 1
                    answers[key]
                else
                    $&
                end
            end

            content_changes.push([rel, result, count])
        end

        named.sort.each do |rel, dir|
            base = File.basename(rel)
            kind = dir ? "folder" : "file"
            answers = {}

            base.scan(NAME_PATTERN).flatten.uniq.each do |key|
                auto = lookup(rules, kind, rel, key)

                if auto then
                    announce(kind, key, rel, auto)
                    answers[key] = auto
                    next
                end

                loop do
                    input = ask(kind, key, rel)
                    break if input.empty?

                    if ! valid_name?(input) then
                        printf(
                            $stderr,
                            "\x1b[1;31m[!] \x1b[0mInvalid name value, must not contain \x1b[0;32m/ \x1b[0mand cannot be \x1b[0;32m. \x1b[0mor \x1b[0;32m..\x1b[0m\n",
                        )
                        next
                    end

                    answers[key] = input
                    break
                end
            end

            next if answers.empty?

            new_base = base.gsub(NAME_PATTERN) {
                answers.fetch($1, $&)
            }

            parent = File.dirname(rel)
            new_rel = parent == "." ?
                new_base :
                File.join(parent, new_base)

            renames.push([rel, new_rel])
        end
    rescue Interrupt
        printf("\n")
        fail_with(
            "Interrupted, no files were changed!",
        )
    end

    seen = {}

    renames.each do |rel, new_rel|
        if File.exist?(
            File.join(ROOT, new_rel),
        ) || File.symlink?(File.join(ROOT, new_rel)) then
            fail_with(
                "Rename: \x1b[0;32m%s \x1b[1;90m-> \x1b[0;32m%s \x1b[0malready exists, no files were changed!",
                rel, new_rel,
            )
        end

        if seen.key?(new_rel) then
            fail_with(
                "Rename: \x1b[0;32m%s \x1b[0mconflicts with another rename, no files were changed!",
                new_rel,
            )
        end

        seen[new_rel] = true
    end

    content_changes.each do |rel, result, count|
        File.binwrite(File.join(ROOT, rel), result)

        printf(
            "\x1b[0;32m[+] \x1b[0mReplaced: \x1b[0;32m%s \x1b[1;90m(\x1b[0;36m%d \x1b[0;37mplaceholder\x1b[1;90m)\x1b[0m\n",
            rel, count,
        )
    end

    renames.sort_by {
        |rel, _| -rel.count("/")
    }.each do |rel, new_rel|
        begin
            File.rename(
                File.join(ROOT, rel),
                File.join(ROOT, new_rel),
            )
        rescue SystemCallError => e
            fail_with(
                "Rename: \x1b[0;32m%s \x1b[0mfailed \x1b[1;90m(\x1b[0;32m%s\x1b[1;90m)\x1b[0m",
                rel, e.message,
            )
        end

        printf(
            "\x1b[0;32m[+] \x1b[0mRenamed: \x1b[0;32m%s \x1b[1;90m-> \x1b[0;32m%s\x1b[0m\n",
            rel, new_rel,
        )
    end

    if content_changes.empty? && renames.empty? then
        printf(
            "\x1b[1;34m[*] \x1b[0mNothing replaced, all placeholders skipped\x1b[0m\n",
        )
    end
end

rules.each do |section, map|
    map.each do |(from, key), rule|
        next if rule[:used]

        printf(
            $stderr,
            "\x1b[0;33m[!] \x1b[0mUnused rule: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[1;90m-> \x1b[1;90m[\x1b[0;36m%s\x1b[1;90m] \x1b[0;36m%s \x1b[0mfrom \x1b[0;32m%s\x1b[0m\n",
            File.basename(RULES), rule[:line], section, key, from,
        )
    end
end

if ! warnings.empty? then
    rename_map = renames.to_h

    warnings.each do |rel, num, msg|
        printf(
            $stderr,
            "\x1b[1;33m[!] \x1b[0mUnfinished: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[1;90m-> \x1b[0;36m%s\x1b[0m\n",
            final_path(rel, rename_map), num, msg,
        )
    end

    fail_with(
        "%d unfinished marker found!",
        warnings.length,
    )
end

# Copyright (c) 2026 Senzdetta