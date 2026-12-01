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
CONFIG = File.join(ROOT, ".action", "config", "plcreplace.txt").freeze
PATTERN = /<--\*\{([^{}\s]+)\}\*-->/.freeze

def fail_with(fmt, *args)
    printf(
        $stderr,
        "\x1b[1;31m[!] \x1b[0m" + fmt + "\n",
        *args,
    )
    exit(1)
end

if ! Dir.exist?(ROOT) then
    fail_with(
        "Root: \x1b[0;32m%s \x1b[0mnot found!",
        ROOT,
    )
end

ignore_dirs = %w[.git]
ignore_files = []

if File.exist?(CONFIG) then
    File.readlines(CONFIG, chomp: true).each_with_index do |raw, idx|
        line = raw.strip
        next if line.empty? || line.start_with?("#")

        kind, sep, value = line.partition(":")
        kind = kind.strip
        value = value.strip.sub(
            %r{\A\./}, "",
        ).sub(%r{/+\z}, "")

        if sep.empty? || value.empty? || ! %w[file folder].include?(kind) then
            fail_with(
                "Config: \x1b[0;32m%s\x1b[1;90m:\x1b[0;32m%d \x1b[0minvalid line!",
                CONFIG.delete_prefix("#{ROOT}/"), idx + 1,
            )
            fail_with(
                "Expected: \x1b[0;32m<file|folder>\x1b[1;90m:\x1b[0;32m<path>\x1b[0m",
            )
        end

        (
            kind == "folder" ?
                ignore_dirs :
                ignore_files
        ).push(value)
    end
end

files = []

Find.find(ROOT) do |path|
    rel = path.delete_prefix(ROOT).delete_prefix("/")
    next if rel.empty?
    next if File.symlink?(path)

    if File.directory?(path) then
        Find.prune if ignore_dirs.include?(rel)
        next
    end

    next if ! File.file?(path)
    next if ignore_files.include?(rel)

    files.push(rel)
end

found = []

files.sort.each do |rel|
    data = File.binread(File.join(ROOT, rel))
    next if data.include?("\0")

    text = data.force_encoding(Encoding::UTF_8)
    next if ! text.valid_encoding?

    keys = text.scan(PATTERN).flatten.uniq
    next if keys.empty?

    found.push([rel, text, keys])
end

if found.empty? then
    printf(
        "\x1b[0;34m[*] \x1b[0mNo placeholders found.\x1b[0m",
    )
    printf("\n")
    exit(0)
end

changes = []

begin
    found.each do |rel, text, keys|
        answers = {}

        keys.each do |key|
            printf(
                "\x1b[0mplcreplace: \x1b[0;32m%s \x1b[0mfrom \x1b[0;32m%s\x1b[0m\n\x1b[1;90m=>\x1b[0m ",
                key, rel,
            )
            $stdout.flush

            input = $stdin.gets

            if input.nil? then
                printf("\n")
                fail_with(
                    "Input: stdin closed, no files were changed!",
                )
            end

            input = input.chomp
            next if input.empty?

            answers[key] = input
        end

        next if answers.empty?

        count = 0

        result = text.gsub(PATTERN) do
            key = $1

            if answers.key?(key) then
                count += 1
                answers[key]
            else
                $&
            end
        end

        changes.push([rel, result, count])
    end
rescue Interrupt
    printf("\n")
    fail_with(
        "Interrupted, no files were changed!",
    )
end

changes.each do |rel, result, count|
    File.binwrite(File.join(ROOT, rel), result)

    printf(
        "\x1b[0;32m[+] \x1b[0mReplaced: \x1b[0;32m%s \x1b[1;90m(\x1b[0;36m%d \x1b[0;37mplaceholders\x1b[1;90m)\x1b[0m\n",
        rel, count,
    )
end

if changes.empty? then
    printf(
        "\x1b[0;34m[+] \x1b[0mNothing replaced\x1b[0m\n",
    )
end

# Copyright (c) 2026 Senzdetta