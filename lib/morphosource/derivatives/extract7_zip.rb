require 'shellwords'

module Morphosource::Derivatives
  class Extract7ZipError < RuntimeError
  end

  # Very simple tool to extract files from an archive using 7Zip, usually to salvage a DEFLATE64 archive
  class Extract7Zip < DerivativeTool
    attr_reader :file, :dir_path

    def initialize(file, dir_path)
      @file = file
      @dir_path = dir_path
    end

    def call
      unless File.exist?(file)
        raise Morphosource::Derivatives::Extract7ZipError.new("Source file: #{file} does not exist")
      end

      internal_call
    end

    protected

    # Paths are shell-escaped, as file names may contain spaces or other shell characters
    def command
      "7zz x -o#{Shellwords.escape(dir_path.to_s)} -y -- #{Shellwords.escape(file.to_s)}"
    end

    def post_process(raw_output)
      if Dir[File.join(dir_path, "**", "*")].count == 0
        raise Morphosource::Derivatives::Extract7ZipError.new("Files not successfully extracted by 7Zip.\nTool command: \"#{command}\"\nTool output:\n\"#{raw_output}\"")
      end
    end
  end
end