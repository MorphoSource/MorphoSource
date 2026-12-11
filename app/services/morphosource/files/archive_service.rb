module Morphosource
  module Files
    # Identifies and extracts archive files across multiple archive file formats
    class ArchiveService
      attr_reader :file, :all_contents_files, :all_contents_file_count,
        :matching_contents_file_count, :matching_contents_file_groups

      #
      # @param [String] file Archive file path
      #
      def initialize(file)
        @file = file
      end

      # @!group Archive reading

      #
      # Read archive file, yielding block for working with archive
      #
      # @param &block Code block interacting with archive
      #
      def read_archive(&block)
        if zip?
          read_zip(&block)
        elsif tar?
          read_tar(&block)
        elsif seven_zip?
          read_seven_zip(&block)
        end
      end

      #
      # Read ZIP archive, yielding block for working with archive
      #
      # @param &block Code block interacting with archive
      #
      def read_zip(&block)
        archive_type = :zip
        begin
          Zip::File.open(file) do |zip|
            zip.restore_permissions = false # setting this as param on .open doesn't work
            yield(zip, archive_type) if block_given?
          end
        rescue Zip::CompressionMethodError
          # Create or find a non-DEFLATE64 temp file copy
          temp_file = Morphosource::ZipDeflate64.non_deflate_64_temp_file(file)
          Zip::File.open(temp_file) do |zip|
            zip.restore_permissions = false # setting this as param on .open doesn't work
            yield(zip, archive_type) if block_given?
          end
        end
      end

      #
      # Read TAR archive, yielding block for working with archive
      #
      # @param &block Code block interacting with archive
      #
      def read_tar(&block)
        archive_type = :tar
        Minitar.open(file) do |tar|
          yield(tar, archive_type) if block_given?
        end
      end

      #
      # Read 7z archive, yielding block for working with archive
      #
      # @param &block Code block interacting with archive
      #
      def read_seven_zip(&block)
        archive_type = :seven_zip
        yield(SevenZipArchive.new(file), archive_type) if block_given?
      end

      # @!endgroup
      # @!group Archive extraction

      #
      # Extract archive files to destination, optionally preserving directory structure
      #
      # @param [String] extract_dest Folder destination, where to extract files
      # @param [Array<String>] files_to_extract Optional, if provided, only listed files will be extracted
      # @param [Boolean] preserve_dir_structure Preserve directory structure from archive? If not, extract all files to destination root
      #
      # @return [Array<String>] List of files extracted with file paths
      #
      def extract_archive(extract_dest, files_to_extract = [], preserve_dir_structure = true)
        raise "Destination to extract files is not a valid directory" if !Dir.exist?(extract_dest)
        if zip?
          extract_zip(extract_dest, files_to_extract, preserve_dir_structure)
        elsif tar?
          extract_tar(extract_dest, files_to_extract, preserve_dir_structure)
        elsif seven_zip?
          extract_seven_zip(extract_dest, files_to_extract, preserve_dir_structure)
        end
      end

      #
      # Extract ZIP archive files to destination, optionally preserving directory structure
      #
      # @param [String] extract_dest Folder destination, where to extract files
      # @param [Array<String>] files_to_extract Optional, if provided, only listed files will be extracted
      # @param [Boolean] preserve_dir_structure Preserve directory structure from archive? If not, extract all files to destination root
      #
      # @return [Array<String>] List of files extracted with file paths
      #
      def extract_zip(extract_dest, files_to_extract = [], preserve_dir_structure = true)
        files_extracted = []
        read_zip do |zip, _|
          # Iterate through input files list or through entire zip
          zip_files = files_to_extract.present? ? files_to_extract : zip
          zip_files.each do |f|
            f_name = f.respond_to?(:name) ? f.name : f
            next if File.basename(f_name).start_with?('.')
            f_subpath = preserve_dir_structure ? f_name : File.basename(f_name)
            f_path = File.join(extract_dest, f_subpath)
            zip_write_entry(zip, f, f_path)
            files_extracted << f_path
          end
        end
        return files_extracted
      end

      #
      # Extract TAR archive files to destination, optionally preserving directory structure
      #
      # @param [String] extract_dest Folder destination, where to extract files
      # @param [Array<String>] files_to_extract Optional, if provided, only listed files will be extracted
      # @param [Boolean] preserve_dir_structure Preserve directory structure from archive? If not, extract all files to destination root
      #
      # @return [Array<String>] List of files extracted with file paths
      #
      def extract_tar(extract_dest, files_to_extract = [], preserve_dir_structure = true)
        files_extracted = []
        read_tar do |tar, _|
          tar.each do |f|
            next if File.basename(f.name).start_with?('.') || (f.respond_to?(:file?) && !f.file?)
            if !files_to_extract.present? || files_to_extract.include?(f.name)
              f_subpath = preserve_dir_structure ? f.name : File.basename(f.name)
              f_path = File.join(extract_dest, f_subpath)
              tar_write_entry(f.read, f_path)
              files_extracted << f_path
            end
          end
        end
        return files_extracted
      end

      #
      # Extract 7z archive files to destination, optionally preserving directory structure
      #
      # @param [String] extract_dest Folder destination, where to extract files
      # @param [Array<String>] files_to_extract Optional, if provided, only listed files will be extracted
      # @param [Boolean] preserve_dir_structure Preserve directory structure from archive? If not, extract all files to destination root
      #
      # @return [Array<String>] List of files extracted with file paths
      #
      def extract_seven_zip(extract_dest, files_to_extract = [], preserve_dir_structure = true)
        files_extracted = []
        read_seven_zip do |archive, _|
          names = archive
            .select { |f| f.file? && !File.basename(f.name).start_with?('.') }
            .map(&:name)
          names &= files_to_extract if files_to_extract.present?
          files_extracted = seven_zip_write_entries(archive, names, extract_dest, preserve_dir_structure)
        end
        return files_extracted
      end

      #
      # Extract single file from archive to destination folder, optionally preserving directory structure
      #
      # @param [String] extract_dest Folder destination, where to extract file
      # @param [String] file_name Name of file to be extracted, should include archive dir path (if present)
      # @param [Boolean] preserve_dir_structure Preserve directory structure from archive? If not, extract to destination root
      #
      def extract_single_file(extract_dest, file_name, preserve_dir_structure = true)
        f_subpath = preserve_dir_structure ? file_name : File.basename(file_name)
        f_path = File.join(extract_dest, f_subpath)

        read_archive do |archive, archive_type|
          if archive_type == :zip
            zip_write_entry(archive, file_name, f_path)
          elsif archive_type == :tar
            archive.each do |f|
              next if File.basename(f.name).start_with?('.') || (f.respond_to?(:file?) && !f.file?)
              if f.name == file_name
                tar_write_entry(f.read, f_path)
              end
            end
          elsif archive_type == :seven_zip
            seven_zip_write_entries(archive, [file_name], extract_dest, preserve_dir_structure)
          end
        end
      end

      #
      # Write file data to file path from ZIP, creating directories if needed.
      #
      # @param zip Zip::File Zip file IO object
      # @param f_data Zip::Entry or string zip file path
      # @param [String] f_path File path to write data to
      #
      def zip_write_entry(zip, f_data, f_path)
        # Remove file if already exists
        FileUtils.rm(f_path) if File.exist?(f_path)

        # Create dir(s) if needed
        dir_path = File.dirname(f_path)
        unless File.directory?(dir_path)
          FileUtils.mkdir_p(dir_path, mode: 0775)
        end

        zip.extract(f_data, f_path)
      end

      #
      # Write file data to file path from TAR, creating directories if needed.
      #
      # @param f_data File byte data
      # @param [String] f_path File path to write data to
      #
      def tar_write_entry(f_data, f_path)
        # Remove file if already exists
        FileUtils.rm(f_path) if File.exist?(f_path)

        # Create dir(s) if needed
        dir_path = File.dirname(f_path)
        unless File.directory?(dir_path)
          FileUtils.mkdir_p(dir_path, mode: 0775)
        end

        File.new(f_path, 'wb')
        File.open(f_path, 'wb') do |output_file|
          output_file.write(f_data)
        end
      end

      #
      # Extract files from 7z archive to destination, refusing any file that would land outside destination.
      #
      # @param archive Morphosource::Files::SevenZipArchive 7z archive
      # @param [Array<String>] names File names within archive to extract
      # @param [String] extract_dest Folder destination, where to extract files
      # @param [Boolean] preserve_dir_structure Preserve directory structure from archive? If not, extract to destination root
      #
      # @return [Array<String>] List of files extracted with file paths
      #
      def seven_zip_write_entries(archive, names, extract_dest, preserve_dir_structure)
        dest_root = File.expand_path(extract_dest) + File::SEPARATOR
        f_paths = names.map do |name|
          f_path = File.join(extract_dest, preserve_dir_structure ? name : File.basename(name))
          unless File.expand_path(f_path).start_with?(dest_root)
            raise SevenZipArchive::Error, "Archive file #{name} would be extracted outside of destination #{extract_dest}"
          end
          f_path
        end

        archive.extract(extract_dest, names, preserve_dir_structure: preserve_dir_structure)
        f_paths
      end

      # @!endgroup
      # @!group Utility methods

      #
      # Read single file from archive, returning either an input stream or file byte data.
      # TAR and 7z files are read whole into memory: use extract_single_file instead for files that may be large.
      #
      # @param [String] file_name File name of file within archive to read, must include archive dir path if present
      #
      # @return Rubyzip entry input stream (for ZIP) or file byte data (for TAR and 7z)
      #
      def get_contents_file(file_name)
        read_archive do |archive, archive_type|
          if archive_type == :zip
            return archive.get_input_stream(file_name)
          elsif archive_type == :tar
            archive.each do |f|
              next if File.basename(f.name).start_with?('.') || (f.respond_to?(:file?) && !f.file?)
              if f.name == file_name
                return f.read
              end
            end
          elsif archive_type == :seven_zip
            return archive.read(file_name)
          end
        end
      end

      #
      # Iterate through archive files, yielding block for interacting with each files
      #
      # @param &block Code block for working with each archive file
      #
      def each_file(&block)
        read_archive do |archive, archive_type|
          archive.each do |f|
            next if File.basename(f.name).start_with?('.') || (f.respond_to?(:file?) && !f.file?)
            yield(f)
          end
        end
      end

      #
      # Return largest group of files of same type in same dir location, with minimum number of files cut-off
      #
      # @param [Array<String>] file_exts File extensions, limits types allowed in group, must be lowercase
      # @param [Integer] cutoff This many or more files are required to be in a group for group to be recognized
      # @param [Array<String>] cutoff_exception_exts File extensions where groups will be recognized even if fewer than cutoff
      #
      # @return [Array(Array<String>,String)] Array of largest file group with file names, and file extension of that group
      #
      def largest_file_group(file_exts, cutoff: 10, cutoff_exception_exts: [])
        group_files_by_type_and_location(file_exts)

        # find largest sub-group for each file ext, if num files >= cutoff or file ext is an exception
        largest_group_by_ext = {}
        matching_contents_file_groups.each do |k, v|
          max = v.max_by { |sub_k, sub_v| sub_v.length }
          largest_group_by_ext[k] = max[1] if (max[1].length >= cutoff || cutoff_exception_exts.include?(k.downcase))
        end

        # return most preferred file group of sufficient size or exceptionality
        chosen_ext = file_exts.find { |ext| largest_group_by_ext.key?(ext) }
        if chosen_ext
          return largest_group_by_ext[chosen_ext], chosen_ext
        else
          return [], nil
        end
      end

      #
      # Iterates through archive files, grouping files by file extension and directory location
      #
      # @param [Array<String>] file_exts File extensions, only files of matching types will be grouped
      #
      def group_files_by_type_and_location(file_exts)
        file_exts = file_exts.map(&:downcase)

        matching_file_groups = {}
        matching_file_count = 0
        all_files = []

        each_file do |file|
          all_files << file.name

          ext = File.extname(file.name).downcase
          if file_exts.include? ext
            matching_file_count += 1
            loc = File.dirname(file.name)
            matching_file_groups[ext] ||= {}
            matching_file_groups[ext][loc] ||= []
            matching_file_groups[ext][loc] << file.name
          end
        end

        @matching_contents_file_groups = matching_file_groups
        @matching_contents_file_count = matching_file_count
        @all_contents_files = all_files
        @all_contents_files_count = all_files.length
      end

      #
      # File extension of archive file
      #
      # @return [String] File extension
      #
      def archive_ext
        File.extname(file).downcase
      end

      #
      # Is Archive TAR format, based on file extension
      #
      # @return [Boolean] Whether Archive is TAR or not
      #
      def tar?
        archive_ext == ".tar"
      end

      #
      # Is Archive ZIP format, based on file extension
      #
      # @return [Boolean] Whether Archive is ZIP or not
      def zip?
        archive_ext == ".zip"
      end

      #
      # Is Archive 7z format, based on file extension
      #
      # @return [Boolean] Whether Archive is 7z or not
      def seven_zip?
        archive_ext == ".7z"
      end
    end
  end
end
