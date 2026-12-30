# What a file's encoding comment makes of its literals. Each file is loaded and
# answers the encoding it was read in and a literal's, and then, with bytes past
# ASCII in it, what those literals are; "refused" is a file that is not Ruby.
require "tmpdir"

COMMENTS = [
  "# plain", "# encoding: utf-8", "# coding: UTF-8", "# -*- coding: utf-8 -*-",
  "# vim: set fileencoding=utf-8 :", "# vim:fileencoding=euc-jp:ts=2", "# encoding = euc-jp",
  "# Encoding: EUC-JP", "# encoding: euc-jp", "# -*- mode: ruby; coding: euc-jp -*-",
  "# -*- coding: shift_jis; frozen_string_literal: true -*-", "# encoding: Windows-31J", "# encoding: cp932",
  "# encoding: big5", "# encoding: binary", "# encoding: ascii-8bit", "# encoding: us-ascii",
  "# encoding: iso-8859-1", "# encoding: gb18030", "# encoding: \"euc-jp\"",
  # Emacs writes the line endings after the name.
  "# coding: utf-8-unix", "# coding: UTF-8-DOS", "# coding: utf-8-mac", "# coding: utf8-mac", "# coding: utf-8-hfs",
  # A name with more after it.
  "# encoding: utf-8.", "# encoding: utf-8, or so", "# encoding: utf-8;", "# encoding: utf-8puts", "# encoding: UTF-8x",
  "# encoding: utf-8_1", "# encoding: big5?", "# encoding: euc-jp.", "# encoding: euc-jp.x", "# encoding: us-ascii.",
  "# -*- coding: euc-jp. -*-", "# -*- coding: utf-8!; mode: ruby -*-", "# coding=euc-jp.", "# coding=utf-8puts",
  "# This file's coding: utf-8.", "# encoding: utf-8-hfs.", "# encoding: utf-8/euc-jp", "# encoding: euc-jp(old)",
  # Not an encoding, or not one a file may be in.
  "# encoding: utf8", "# encoding: latin-1", "# encoding: utf-16le", "# encoding: utf-7", "# encoding: nope",
  "# encoding: euc", "# encoding: .utf-8", "# encoding: \"utf-8.\"", "# encoding: \"utf-8", "# -*- coding: \"utf-8.\"; mode: ruby -*-",
  "# encoding: \"euc-jp.\"", "# encoding: euc-jpx",
  # Not the comment.
  "# decoding the encoding", "# encoding", "# encoding:", "# encoding: ", "# codings: euc-jp",
  # Where the comment is.
  "\n# encoding: euc-jp", "#!ruby\n# encoding: euc-jp", "#!ruby\n# encoding: euc-jp.", "#!ruby\n\n# encoding: euc-jp",
  "#!/usr/bin/env rackup\n# encoding: euc-jp", "#!/bin/sh\n# encoding: nope", "\uFEFF#!ruby\n# encoding: euc-jp",
  "#!/usr/bin/env rackup\n# frozen_string_literal: true", "# one\n# encoding: euc-jp", "$x = 1 # encoding: euc-jp", "   # encoding: euc-jp", "# encoding: euc-jp\r",
  "\uFEFF# encoding: utf-8", "# encoding: euc-jp\n# encoding: big5",
]

ASCII = "\n$seen = [__ENCODING__, 'a'.encoding]\n"
BYTES = "\n$seen = ['\xC3\xA9'.encoding, '\xC3\xA9'.size, '\xC3\xA9'.valid_encoding?, :'\xC3\xA9'.encoding, :abc.encoding]\n".b

def answer(file, source)
  File.binwrite(file, source)
  load file
  $seen.join(" ")
rescue SyntaxError, ArgumentError
  "refused"
end

Dir.mktmpdir do |dir|
  COMMENTS.each_with_index do |comment, at|
    file = File.join(dir, "f#{at}.rb")
    puts "#{comment.dump}: #{answer(file, comment.b + ASCII)} | #{answer(file, comment.b + BYTES)}"
  end
end
