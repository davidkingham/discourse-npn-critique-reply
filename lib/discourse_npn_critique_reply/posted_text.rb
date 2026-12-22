# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # The `npn_visual_notes` payload keeps a critique's words a second time, so
  # that the workspace can put them back where they were written: the overall
  # critique, and the notes of each image. A post can also be changed without
  # the workspace, with Discourse's own editor, by its author or by staff. Then
  # the payload still has the old words, and an update from the workspace would
  # put them back in place of the correction.
  #
  # The post is what members read, so it wins: `apply` returns the payload with
  # the words that are in the post now. A post that nobody changed gets its
  # payload back untouched.
  #
  # Words without a place in the workspace, such as a line below the last
  # image, join the end of the overall critique. Then, and when an image or a
  # recording was taken out, `unplaced_changes` is true, and the workspace asks
  # the critic to look.
  class PostedText
    # As the workspace writes them, now and before June 30, 2026.
    IMAGE_HEADING =
      /\A(?:## Visual Notes(?: for (?<label>.+))?|Visual notes based on (?<label>.+):)\z/
    EXAMPLE_HEADING = /\AProcessing example based on .+:\z/
    IMAGE_NUMBER = /\AImage (\d+)\z/
    ANY_AUDIO = /!\[[^\]\n]*\|audio\]\([^)\s]+\)/

    def self.apply(post)
      payload = post.custom_fields["npn_visual_notes"]
      new(post, payload).apply
    rescue => e
      Discourse.warn_exception(
        e,
        message:
          "[discourse-npn-critique-reply] failed to compare a critique " \
            "with its post (post=#{post&.id})",
      )
      payload
    end

    def self.digest(raw)
      Digest::SHA1.hexdigest(raw.to_s)
    end

    def initialize(post, payload)
      @post = post
      @payload = payload
    end

    def apply
      # Before version 2 the payload had no words. The workspace reads the post.
      return @payload unless @payload.is_a?(Hash) && @payload["schema_version"].to_i >= 2

      @raw = with_embeds_on_their_own_lines(@post.raw.gsub("\r\n", "\n"))
      return @payload if as_written?

      read_post
      return @payload if @placed && tidy(@overall) == tidy(stored_overall) && same_notes?
      corrected_payload
    end

    private

    # True when the post holds the stored words in their order, with nothing
    # between them but what the workspace adds.
    def as_written?
      return false if embeds.any? { |embed| @raw.exclude?(embed) }

      rest = tidy(@raw)
      words = [stored_overall, *sources.map { |source| source["notes"] }]
      words
        .map { |text| tidy(text) }
        .reject(&:empty?)
        .each do |text|
          before, found, rest = rest.partition(text)
          return false if found.empty? || !only_structure?(before)
        end
      only_structure?(rest)
    end

    def only_structure?(text)
      text.lines.all? do |line|
        line = line.strip
        line.empty? || embed?(line) || IMAGE_HEADING.match?(line) || EXAMPLE_HEADING.match?(line)
      end
    end

    def read_post
      overall, unplaced = [], []
      notes = {}
      seen = []
      section = nil
      target = overall
      @placed = true

      lines = @raw.lines(chomp: true)
      lines.each_with_index do |line, number|
        text = line.strip
        if (heading = IMAGE_HEADING.match(text))
          section = image_under(heading, lines.drop(number + 1))
          @placed = false if section.nil? || notes.key?(section)
          target = section ? (notes[section] ||= []) : unplaced
        elsif EXAMPLE_HEADING.match?(text)
          section = nil
          target = unplaced
        elsif embed?(text)
          seen << text
          next if text == voice_embed
          @placed = false if (image = image_of(text)) && image != section
          section = nil
          target = unplaced
        else
          target << line
        end
      end

      @placed = false if unplaced.any?(&:present?) || (embeds - seen).any?
      @overall = [overall, unplaced].map { |part| join(part) }.reject(&:empty?).join("\n\n")
      @notes = notes.transform_values { |part| join(part) }.reject { |_, text| text.empty? }
    end

    # An image or a heading that is left out leaves its blank lines behind.
    def join(lines)
      lines.join("\n").gsub(/\n{3,}/, "\n\n").strip
    end

    # The image that a heading belongs to: the one that follows it, or for notes
    # without an image, the one that it names.
    def image_under(heading, lines)
      lines.each do |line|
        text = line.strip
        break if IMAGE_HEADING.match?(text) || EXAMPLE_HEADING.match?(text)
        image = embed?(text) && image_of(text)
        return image if image
      end

      label = heading[:label]
      number = label&.match(IMAGE_NUMBER)
      index = number ? number[1].to_i - 1 : 0
      indexes = sources.map { |source| source["image_index"].to_i }
      return index if indexes.include?(index)
      indexes.first if indexes.one?
    end

    def same_notes?
      stored = sources.to_h { |source| [source["image_index"].to_i, tidy(source["notes"])] }
      stored.reject { |_, text| text.empty? } == @notes.transform_values { |text| tidy(text) }
    end

    def corrected_payload
      payload = @payload.deep_dup
      payload["overall_critique_text"] = @overall
      payload["sources"] = sources.map do |source|
        source.merge("notes" => @notes[source["image_index"].to_i].to_s)
      end
      payload["unplaced_changes"] = true unless @placed
      payload
    end

    def stored_overall
      @payload["overall_critique_text"]
    end

    # In the order of the post. Critiques of one image once had no `sources`.
    def sources
      @sources ||=
        begin
          list = Array(@payload["sources"]).select { |source| source.is_a?(Hash) }
          if list.empty?
            list = [
              @payload.slice("source", "visual_output", "image_transform").merge(
                "image_index" => 0,
              ),
            ]
          end
          list.sort_by { |source| source["image_index"].to_i }
        end
    end

    # Every image and recording that the workspace put in the post, as it
    # stands there now: resizing an image changes the text in its brackets.
    def with_embeds_on_their_own_lines(raw)
      @images = {}
      @embeds = []
      known = sources.map { |source| [source["image_index"].to_i, source["visual_output"]] }
      known << [nil, @post.custom_fields["npn_processing_example"]&.dig("example_upload")]

      known.each do |index, upload|
        next if upload.blank?
        raw = isolate(raw, embed_pattern(upload)) { |embed| @images[embed] = index if index }
      end
      if (upload = @post.custom_fields["npn_voice_note"]&.dig("upload"))
        raw = isolate(raw, embed_pattern(upload)) { |embed| @voice_embed = embed }
      elsif raw.match?(ANY_AUDIO)
        raw = isolate(raw, ANY_AUDIO) { |embed| @voice_embed = embed }
      end
      raw
    end

    def embed_pattern(upload)
      urls = [upload["short_url"], upload["url"]].compact_blank
      /!\[[^\]\n]*\]\((?:#{Regexp.union(urls)})\)/ if urls.any?
    end

    def isolate(raw, pattern)
      return raw if pattern.nil?
      embed = raw[pattern]
      @embeds << (embed || pattern.source)
      return raw if embed.nil?
      yield embed
      raw.sub(embed) { "\n\n#{embed}\n\n" }
    end

    attr_reader :embeds, :voice_embed

    def embed?(text)
      @embeds.include?(text)
    end

    def image_of(text)
      @images[text]
    end

    # Extra blank lines and spaces at the end of a line change nothing.
    def tidy(text)
      TextCleaner
        .normalize_whitespaces(text.to_s.gsub("\r\n", "\n"))
        .lines
        .map(&:rstrip)
        .join("\n")
        .gsub(/\n{3,}/, "\n\n")
        .strip
    end
  end
end
