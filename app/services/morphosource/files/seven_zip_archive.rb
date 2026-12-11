require 'open3'
require 'tempfile'

module Morphosource
  module Files
    # Reads and extracts 7z archives with the 7-Zip command line tool (7zz), as no maintained Ruby library supports 7z.
    # Entries respond to #name and #file? like rubyzip and minitar entries, so ArchiveService can iterate all archive
    # types alike.
    class SevenZipArchive
      include Enumerable

      class Error < RuntimeError
      end

      Entry = Struct.new(:name, :size, :directory) do
        def file?
          !directory
        end
      end

      # Switches used by every command:
      #   -p         empty password, so an encrypted archive fails immediately instead of waiting for a password
      #   -spd       disable wildcard matching, so file names containing * or ? are matched literally
      #   -sccUTF-8  UTF-8 console output, so non-ASCII file names are listed consistently
      COMMON_SWITCHES = ['-p', '-spd', '-sccUTF-8'].freeze

      attr_reader :file

      #
      # @param [String, Pathname] file 7z archive file path
      #
      def initialize(file)
        @file = file.to_s
        raise Errno::ENOENT, @file unless File.exist?(@file)
      end

      #
      # All archive entries, including directories and hidden files
      #
      # @return [Array<Entry>] Archive entries
      #
      def entries
        @entries ||= parse_entries(run('l', '-slt', '-ba', *COMMON_SWITCHES, '--', file))
      end

      def each(&block)
        entries.each(&block)
      end

      #
      # Read single file from archive into memory. Use #extract instead for files that may be large.
      #
      # @param [String] name File name within archive, must include archive dir path if present
      #
      # @return [String, nil] File byte data, or nil if archive has no such file
      #
      def read(name)
        return nil unless entries.any? { |e| e.file? && e.name == name }
        run('e', '-so', *COMMON_SWITCHES, '--', file, name)
      end

      #
      # Extract files from archive to destination, optionally preserving directory structure
      #
      # @param [String, Pathname] extract_dest Folder destination, where to extract files
      # @param [Array<String>] names File names within archive to extract, must include archive dir paths if present
      # @param [Boolean] preserve_dir_structure Preserve directory structure from archive? If not, extract all files to destination root
      #
      def extract(extract_dest, names, preserve_dir_structure: true)
        return if names.empty?

        # Pass names in a list file, as image series archives may hold more names than fit on a command line
        Tempfile.create(['7z_extract_list', '.txt']) do |list_file|
          list_file.write(names.join("\n"))
          list_file.flush
          run(
            preserve_dir_structure ? 'x' : 'e',
            '-y', '-bso0', '-bsp0', "-o#{extract_dest}", "-i@#{list_file.path}", '-scsUTF-8',
            *COMMON_SWITCHES, '--', file
          )
        end
      end

      private

      #
      # Run 7zz with arguments passed directly (not through a shell)
      #
      # @return [String] Command standard output
      #
      def run(*args)
        command = ['7zz', *args]
        stdout, stderr, status = Open3.capture3(*command, stdin_data: '', binmode: true)
        unless status.success?
          raise Error, "7-Zip command failed with exit status #{status.exitstatus}: #{command.join(' ')}\n#{stderr.presence || stdout}"
        end
        stdout
      end

      #
      # Parse technical listing (7zz l -slt) into entries. Each entry is a block of "Key = Value" lines.
      #
      def parse_entries(listing)
        listing.force_encoding(Encoding::UTF_8).split(/\n{2,}/).filter_map do |block|
          fields = block.lines.each_with_object({}) do |line, h|
            key, value = line.chomp.split(' = ', 2)
            h[key] = value if value
          end
          next if fields['Path'].blank?

          Entry.new(fields['Path'], fields['Size'].to_i, directory?(fields))
        end
      end

      # 7z listings mark directories with a D in the Windows attributes (e.g. "D drwxr-xr-x"), or with a leading d
      # when only POSIX attributes are present. Other formats 7-Zip can open list a Folder field instead.
      def directory?(fields)
        return true if fields['Folder'] == '+'
        attributes = fields['Attributes'].to_s.split.first.to_s
        attributes.include?('D') || attributes.start_with?('d')
      end
    end
  end
end
