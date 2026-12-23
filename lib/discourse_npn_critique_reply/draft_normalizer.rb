# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # Server-side mirror of the client-side annotation normalizer in
  # `assets/javascripts/discourse/lib/npn-critique-reply-annotation-schema.js`.
  # Accepts arbitrary client payloads, drops anything malformed, enforces
  # caps, and returns the canonical v1 draft shape.
  #
  # The frontend's normalizer is the source-of-truth visual layer; this
  # module exists so the server can refuse to store junk (or worse,
  # one user's renderer-specific payload that no other browser can read).
  # Never raises — callers can pass anything.
  module DraftNormalizer
    # v2 adds the separated written-text fields so a draft preserves
    # overall critique prose and per-image visual-note commentary as
    # distinct values instead of one `critique_text` body:
    #   - `overall_critique_text` (the work-as-a-whole response)
    #   - `image_notes_by_image` ({ "0" => "...", "1" => "..." })
    #   - `active_writing_context` ("overall" | "image")
    # Backward compatible: a v1 draft (only `critique_text`) restores
    # with its text mapped into `overall_critique_text`. `critique_text`
    # is still emitted for one cycle so an old client never sees a draft
    # without it.
    SCHEMA_VERSION = 2

    # Caps mirror the client-side constants. Keep in sync with
    # npn-critique-reply-annotation-schema.js.
    MAX_CRITIQUE_TEXT_LENGTH = 50_000
    MAX_ANNOTATION_COUNT = 100
    MAX_PIN_COUNT = 50
    # One crop PER SUBMISSION IMAGE — submissions can carry up to 5
    # images, and the multi-image picker lets the critic add a crop
    # suggestion on each. Was 1 before the multi-image rollout; bump
    # to 5 so a critic flagging crop suggestions across the whole
    # set doesn't have any silently dropped at the seen-id dedupe.
    MAX_CROP_COUNT = 5
    MAX_EYE_PATH_COUNT = 4
    # Bumped from 10 → 40 so drag-to-trace Eye Path captures a
    # smooth-looking curve. Old client payloads stayed under 10, so
    # the bump is compatible in both directions.
    MAX_EYE_PATH_POINTS = 40
    # Closed-area "Draw Area" path variant for attention_pull /
    # strong_area. Client samples + simplifies (Douglas-Peucker) so
    # paths arrive trimmed; this cap is a defensive backstop. Min
    # points enforces enough structure to render a shape (4 points
    # = a triangle that auto-closes to a quad-ish blob).
    MAX_AREA_PATH_POINTS = 50
    MIN_AREA_PATH_POINTS = 4
    # Minimum bounding-box dimension for a path-shape area marker.
    # If a drag's bounding box is below this threshold along BOTH
    # axes, treat it as an accidental tap rather than a real shape.
    MIN_AREA_PATH_DIM_PCT = 3.0
    # Area-note caps match the legacy attention_pull caps — the two
    # share an in-memory array, an A<N> label namespace, and the
    # same UX workload. A mixed payload during transition counts
    # the two kinds independently against their own caps; in
    # practice the client rewrites everything as area_note on save.
    MAX_AREA_NOTE_COUNT = 8
    MAX_ATTENTION_PULL_COUNT = 8
    MAX_STRONG_AREA_COUNT = 8
    MAX_DIRECTION_ARROW_COUNT = 8
    MAX_RELATIONSHIP_ARROW_COUNT = 8
    MIN_ARROW_DISTANCE_PCT = 3.0

    ACTIVE_KINDS = %w[
      pin
      crop
      eye_path
      area_note
      attention_pull
      strong_area
      direction_arrow
      relationship_arrow
    ].freeze

    # What a draft holds of the screen: what the critic looks at, and none of
    # their work. As VIEW_FIELDS in npn-critique-reply-drafts.js.
    VIEW_FIELDS = %w[
      selected_image_index
      active_writing_context
      large_image_view
      project_view
      ui
    ].freeze

    UI_ALLOWED_KEYS = %w[prompts_hidden prompts_expanded].freeze

    # Which writing context the textarea was last editing. The modal
    # uses one textarea with a switcher between the overall critique and
    # the selected image's notes; this restores the user to where they
    # left off. Anything off-whitelist falls back to "overall".
    WRITING_CONTEXTS = %w[overall image].freeze
    DEFAULT_WRITING_CONTEXT = "overall"

    # Allowed values for the persisted large-image-view selection.
    # Any other string is normalised to nil and the client falls
    # back to the auto-switch default on restore. Kept in sync with
    # `LARGE_IMAGE_VIEWS` in the modal component.
    LARGE_IMAGE_VIEWS = %w[reference processing_example].freeze

    # Project critiques: which left-pane view the critic was on — the whole
    # project wall, or one image in focus mode (with the visual tools).
    PROJECT_VIEWS = %w[wall focus].freeze
    DEFAULT_PROJECT_VIEW = "wall"

    # Project critiques: the critic's keep/cut tags, keyed by the image's
    # project number ("4", "A1"). Originals take strongest/keep/unsure/cut;
    # alternates ("A…") take only bring_in. Mirrors EDIT_TAGS in
    # discourse-npn-submissions' npn-project-edit.js.
    PROJECT_EDIT_TAGS_ORIGINAL = %w[strongest keep unsure cut].freeze
    PROJECT_EDIT_TAGS_ALTERNATE = %w[bring_in].freeze
    MAX_PROJECT_EDIT_TAGS = 100

    # Project critiques: the critic's "Suggest a hang" work in progress
    # (discourse-npn-submissions' npn-hang-suggester): a label, their order
    # of project numbers, ranks on hung prints, and their hang settings.
    PROJECT_NUMBER_REGEXP = /\AA?[1-9]\d{0,2}\z/
    PROJECT_SUGGESTION_RANKS = %w[strongest keep unsure].freeze
    MAX_PROJECT_SUGGESTION_PRINTS = 60
    MAX_PROJECT_SUGGESTION_LABEL = 100
    PROJECT_HANG_CHOICES = {
      "layout" => %w[line rows lead free],
      "wall" => %w[warm gray charcoal],
      "mat" => %w[none white offwhite black],
      "frame" => %w[none black wood white],
      "unit" => %w[in cm],
      "book_format" => %w[portrait square landscape],
    }.freeze
    PROJECT_SPREAD_SIDES = %w[right left full].freeze
    PROJECT_HANG_MAT_WIDTHS = [2, 3, 4].freeze
    PROJECT_HANG_SIZES = [8, 10, 12, 14, 16, 20, 24, 30, 36, 40, 48, 60].freeze

    module_function

    # Returns a fully-normalized draft hash ready for PluginStore. The
    # caller must supply `topic_id` and `user_id` separately — we never
    # trust them off the client payload.
    def normalize(payload, topic_id:, user_id:)
      payload = {} unless payload.is_a?(Hash)
      payload = payload.deep_stringify_keys

      {
        "schema_version" => SCHEMA_VERSION,
        "topic_id" => topic_id.to_i,
        "user_id" => user_id.to_i,
        "updated_at" => Time.now.utc.iso8601,
        # Which save this is, and the keys its words went through. See
        # PostAttempt and DraftStore.delete_posted.
        "version" => normalize_version(payload["version"]),
        "keys" => PostAttempt.clean_keys(payload["keys"]),
        "selected_image_version_key" =>
          normalize_string(payload["selected_image_version_key"]),
        # Multi-image picker. Index of the submission image the critic
        # was last viewing (0 = primary). Defaults to 0 — both the
        # legacy single-image case and any draft predating this field
        # land on the primary image after restore.
        "selected_image_index" =>
          normalize_image_index(payload["selected_image_index"]),
        "critique_text" => normalize_text(payload["critique_text"]),
        # v2 overall critique text. Falls back to the legacy
        # `critique_text` when absent so a v1 draft restores its body
        # into the overall context rather than losing it.
        "overall_critique_text" =>
          normalize_text(
            payload.key?("overall_critique_text") ? payload["overall_critique_text"] : payload["critique_text"],
          ),
        # v2 per-image notes map: `{ "0" => "...", "1" => "..." }`.
        # Parallel to `annotations_by_image`; keys are stringified image
        # indices, values are the commentary tied to that image's visual
        # notes. Blank entries are dropped so the map stays compact.
        "image_notes_by_image" =>
          normalize_image_notes_by_image(payload["image_notes_by_image"]),
        # v2 last-active writing context for the shared textarea.
        "active_writing_context" =>
          normalize_writing_context(payload["active_writing_context"]),
        "annotations" => normalize_annotations(payload["annotations"]),
        # Multi-image annotations map. Submissions can carry up to 5
        # images; each image keeps its own annotation set. Stored as
        # `{ "0" => [..], "1" => [..], ... }` so JSON round-trip keys
        # are clean strings; restore parses the keys back to ints.
        # When missing (legacy drafts), the client falls back to the
        # flat `annotations` array with per-entry image_index.
        "annotations_by_image" =>
          normalize_annotations_by_image(payload["annotations_by_image"]),
        # Optional rotate/flip applied to the primary image during
        # annotation. Stored only when non-identity. Edit-reopen
        # uses it to rebake the original upload through the same
        # transform so annotations land on the right pixels.
        "image_transform" =>
          normalize_image_transform(payload["image_transform"]),
        # Per-image transform map for multi-image drafts. Parallel
        # to `annotations_by_image`. Keys are stringified image
        # indices; values are normalized transform hashes. Identity
        # entries are dropped so the map stays compact.
        "image_transforms_by_image" =>
          normalize_image_transforms_by_image(
            payload["image_transforms_by_image"]
          ),
        # Processing example draft entry — flat shape, see
        # ProcessingExampleNormalizer.normalize_for_draft. May be nil
        # when the user has no upload pending; the client treats both
        # missing and nil as "no example".
        "processing_example" =>
          ProcessingExampleNormalizer.normalize_for_draft(payload["processing_example"]),
        # Voice note (experimental): the uploaded recording plus the
        # pointer timeline captured with it. Nil when there is none.
        "voice_note" => VoiceNoteNormalizer.normalize_for_draft(payload["voice_note"]),
        # Persisted large-image view selection. Null when missing or
        # when the value isn't in the whitelist; client restore falls
        # back to its auto-switch default in that case.
        "large_image_view" => normalize_large_image_view(payload["large_image_view"]),
        "project_view" => normalize_project_view(payload["project_view"]),
        "project_edit_tags" => normalize_project_edit_tags(payload["project_edit_tags"]),
        "project_suggestion" => normalize_project_suggestion(payload["project_suggestion"]),
        "ui" => normalize_ui(payload["ui"]),
      }
    end

    def normalize_version(value)
      str = value.to_s
      str if str.match?(/\A[a-zA-Z0-9-]{16,40}\.\d{1,9}\z/)
    end

    def normalize_large_image_view(value)
      return nil if value.nil?
      str = value.to_s.strip
      LARGE_IMAGE_VIEWS.include?(str) ? str : nil
    end

    def normalize_project_view(value)
      str = value.to_s.strip
      PROJECT_VIEWS.include?(str) ? str : DEFAULT_PROJECT_VIEW
    end

    # `{ "4" => "keep", "A1" => "bring_in" }`. Keys must look like a project
    # number; a tag that doesn't fit the key's kind (bring_in on an original,
    # keep on an alternate) is dropped.
    def normalize_project_edit_tags(value)
      return {} unless value.is_a?(Hash)
      out = {}
      value.each do |k, v|
        break if out.size >= MAX_PROJECT_EDIT_TAGS
        key = k.to_s.strip.upcase
        next unless key.match?(/\AA?[1-9]\d{0,2}\z/)
        tag = v.to_s.strip
        allowed = key.start_with?("A") ? PROJECT_EDIT_TAGS_ALTERNATE : PROJECT_EDIT_TAGS_ORIGINAL
        out[key] = tag if allowed.include?(tag)
      end
      out
    end

    # `{ "label" => "Option A", "order" => ["9", "8", "A1"],
    #    "ranks" => { "9" => "strongest" }, "hang" => { … } }` or nil.
    def normalize_project_suggestion(value)
      return nil unless value.is_a?(Hash)
      value = value.to_h.stringify_keys

      order =
        Array(value["order"])
          .map { |n| n.to_s.strip.upcase }
          .select { |n| n.match?(PROJECT_NUMBER_REGEXP) }
          .uniq
          .first(MAX_PROJECT_SUGGESTION_PRINTS)
      return nil if order.empty?

      ranks = {}
      if value["ranks"].is_a?(Hash)
        value["ranks"].each do |k, v|
          key = k.to_s.strip.upcase
          rank = v.to_s.strip
          ranks[key] = rank if order.include?(key) && PROJECT_SUGGESTION_RANKS.include?(rank)
        end
      end

      {
        "label" => value["label"].to_s.gsub(/[\r\n]/, " ").strip[0, MAX_PROJECT_SUGGESTION_LABEL],
        "order" => order,
        "ranks" => ranks,
        "hang" => normalize_project_hang(value["hang"]),
      }
    end

    def normalize_project_hang(value)
      return nil unless value.is_a?(Hash)
      value = value.to_h.stringify_keys
      out = {}
      PROJECT_HANG_CHOICES.each do |key, allowed|
        str = value[key].to_s
        out[key] = str if allowed.include?(str)
      end
      width = value["mat_width"].to_i
      out["mat_width"] = width if PROJECT_HANG_MAT_WIDTHS.include?(width)
      if value["sizes"].is_a?(Hash)
        sizes = {}
        value["sizes"].each do |k, v|
          break if sizes.size >= MAX_PROJECT_SUGGESTION_PRINTS
          id = k.to_s
          size = v.to_i
          sizes[id] = size if id.match?(/\A\d+\z/) && PROJECT_HANG_SIZES.include?(size)
        end
        out["sizes"] = sizes
      end
      # Salon hang: a print's centre, [x, y] in inches, by upload id.
      if value["positions"].is_a?(Hash)
        positions = {}
        value["positions"].each do |k, v|
          break if positions.size >= MAX_PROJECT_SUGGESTION_PRINTS
          id = k.to_s
          next unless id.match?(/\A\d+\z/) && v.is_a?(Array) && v.size == 2
          x, y = v.map { |n| Float(n, exception: false) }
          next if x.nil? || y.nil? || !x.between?(0, 2400) || !y.between?(0, 300)
          positions[id] = [x.round(1), y.round(1)]
        end
        out["positions"] = positions if positions.any?
      end
      # A book: the cover upload and the spreads (one image with a side, or
      # two facing images), by upload id.
      cover = value["cover"].to_i
      out["cover"] = cover if cover.positive?
      if value["spreads"].is_a?(Array)
        spreads =
          value["spreads"]
            .first(MAX_PROJECT_SUGGESTION_PRINTS)
            .filter_map do |spread|
              spread = spread.to_h.stringify_keys if spread.respond_to?(:to_h)
              next unless spread.is_a?(Hash)
              ids = Array(spread["ids"]).map(&:to_i).select(&:positive?).first(2)
              next if ids.empty?
              next { "ids" => ids } if ids.size == 2
              side = spread["side"].to_s
              { "ids" => ids, "side" => PROJECT_SPREAD_SIDES.include?(side) ? side : "right" }
            end
        out["spreads"] = spreads if spreads.any?
      end
      out.presence
    end

    def normalize_writing_context(value)
      str = value.to_s.strip
      WRITING_CONTEXTS.include?(str) ? str : DEFAULT_WRITING_CONTEXT
    end

    # Per-image notes map: `{ "0" => "...", "1" => "...", ... }`.
    # Parallel to `normalize_annotations_by_image`. Non-integer keys are
    # dropped; values run through normalize_text (so the per-image cap
    # matches the overall critique cap), and blank entries are omitted so
    # the stored map only carries images that actually have commentary.
    def normalize_image_notes_by_image(value)
      return {} unless value.is_a?(Hash)
      out = {}
      value.each do |k, v|
        idx = Integer(k.to_s, exception: false)
        next if idx.nil? || idx.negative?
        text = normalize_text(v)
        out[idx.to_s] = text unless text.strip.empty?
      end
      out
    end

    # Submission multi-image picker index. Coerce to a non-negative
    # integer; anything weird collapses to 0 (the primary image, which
    # is the legacy single-image default).
    def normalize_image_index(value)
      return 0 if value.nil?
      i = value.to_i
      i >= 0 ? i : 0
    end

    # Optional rotate/flip transform applied to a source image during
    # annotation. Whitelists rotation to 0/90/180/270 and coerces
    # flip_h / flip_v to plain booleans. Identity (no rotation, no
    # flips) collapses to nil so the caller can omit the field.
    VALID_IMAGE_TRANSFORM_ROTATIONS = [0, 90, 180, 270].freeze

    def normalize_image_transform(value)
      return nil unless value.is_a?(Hash)
      rot = value["rotation"].to_i
      rot = 0 if VALID_IMAGE_TRANSFORM_ROTATIONS.exclude?(rot)
      flip_h = value["flip_h"] == true
      flip_v = value["flip_v"] == true
      return nil if rot.zero? && !flip_h && !flip_v
      { "rotation" => rot, "flip_h" => flip_h, "flip_v" => flip_v }
    end

    # Per-image transform map: `{ "0" => {..}, "1" => {..}, ... }`.
    # Parallel to `normalize_annotations_by_image`. Identity entries
    # are dropped so the map stays minimal.
    def normalize_image_transforms_by_image(value)
      return {} unless value.is_a?(Hash)
      out = {}
      value.each do |k, v|
        idx = Integer(k.to_s, exception: false)
        next if idx.nil? || idx.negative?
        normalized = normalize_image_transform(v)
        out[idx.to_s] = normalized if normalized
      end
      out
    end

    # Per-image annotations map: `{ "0" => [..], "1" => [..], ... }`.
    # Each value is normalized through the regular annotation path so
    # the same caps + kind-whitelist apply per image. Non-integer keys
    # or non-array values are silently dropped — partial corruption
    # shouldn't poison an otherwise restorable draft.
    def normalize_annotations_by_image(value)
      return {} unless value.is_a?(Hash)
      out = {}
      value.each do |k, v|
        idx = Integer(k.to_s, exception: false)
        next if idx.nil? || idx.negative?
        next unless v.is_a?(Array)
        normalized = normalize_annotations(v)
        out[idx.to_s] = normalized if normalized.any?
      end
      out
    end

    def normalize_text(value)
      return "" if value.nil?
      str = value.to_s
      str.length > MAX_CRITIQUE_TEXT_LENGTH ? str[0, MAX_CRITIQUE_TEXT_LENGTH] : str
    end

    # Short single-line fields (annotation notes/labels, version keys). Capped
    # so a crafted payload can't inflate the stored custom field — which is
    # reserialized to every viewer on every topic-page load — with megabyte
    # strings. Long-form critique prose uses normalize_text (50k) instead.
    MAX_STRING_LENGTH = 2000

    def normalize_string(value)
      return nil if value.nil?
      str = value.to_s.strip
      return nil if str.empty?
      str.length > MAX_STRING_LENGTH ? str[0, MAX_STRING_LENGTH] : str
    end

    def normalize_ui(value)
      out = {}
      return out unless value.is_a?(Hash)
      value.each do |k, v|
        next if UI_ALLOWED_KEYS.exclude?(k.to_s)
        out[k.to_s] = !!v
      end
      out
    end

    def normalize_annotations(raw)
      return [] unless raw.is_a?(Array)

      pin_count = 0
      crop_count = 0
      eye_path_count = 0
      area_note_count = 0
      attention_pull_count = 0
      strong_area_count = 0
      direction_arrow_count = 0
      relationship_arrow_count = 0
      seen_ids = {}
      out = []

      raw.each do |entry|
        break if out.length >= MAX_ANNOTATION_COUNT
        next unless entry.is_a?(Hash)
        kind = entry["kind"] || entry[:kind]
        next if ACTIVE_KINDS.exclude?(kind.to_s)

        normalized =
          case kind.to_s
          when "pin"
            next if pin_count >= MAX_PIN_COUNT
            normalize_pin(entry).tap { |n| pin_count += 1 if n }
          when "crop"
            next if crop_count >= MAX_CROP_COUNT
            normalize_rect(entry, kind: "crop").tap do |n|
              if n
                ar = (entry["aspect_ratio"] || entry[:aspect_ratio]).to_s
                n["aspect_ratio"] = ar.empty? ? "free" : ar
                # Multi-image critiques tag each crop with "Crop 1",
                # "Crop 2", ... so the cooked-post decorator can
                # disambiguate. Single-crop critiques omit label —
                # token in the prose stays "[Crop]" via the legacy
                # fallback in buildAnnotationLabelMap.
                label = normalize_string(entry["label"] || entry[:label])
                n["label"] = label if label
                crop_count += 1
              end
            end
          when "eye_path"
            next if eye_path_count >= MAX_EYE_PATH_COUNT
            normalize_eye_path(entry).tap { |n| eye_path_count += 1 if n }
          when "area_note"
            # Canonical area kind post-unification — same geometry
            # validation as attention_pull, same A<N> label namespace.
            next if area_note_count >= MAX_AREA_NOTE_COUNT
            normalize_area(entry, kind: "area_note").tap do |n|
              area_note_count += 1 if n
            end
          when "attention_pull"
            # Legacy. Existing drafts and posts may still carry this
            # kind. Validated and persisted as-is; the client re-emits
            # as area_note on the next save.
            next if attention_pull_count >= MAX_ATTENTION_PULL_COUNT
            normalize_area(entry, kind: "attention_pull").tap do |n|
              attention_pull_count += 1 if n
            end
          when "strong_area"
            next if strong_area_count >= MAX_STRONG_AREA_COUNT
            normalize_area(entry, kind: "strong_area").tap do |n|
              strong_area_count += 1 if n
            end
          when "direction_arrow"
            next if direction_arrow_count >= MAX_DIRECTION_ARROW_COUNT
            normalize_arrow(entry, kind: "direction_arrow").tap do |n|
              direction_arrow_count += 1 if n
            end
          when "relationship_arrow"
            next if relationship_arrow_count >= MAX_RELATIONSHIP_ARROW_COUNT
            normalize_arrow(entry, kind: "relationship_arrow").tap do |n|
              relationship_arrow_count += 1 if n
            end
          end

        next unless normalized
        id = normalized["id"]
        next if seen_ids.key?(id)
        seen_ids[id] = true
        # Multi-image scope: each per-kind normalizer above returns
        # just its geometry + label/note fields. image_index lives
        # at the wire level — clients send 0 for the primary image
        # and 1..N for additional submission images. Preserve it
        # here so the edit-reopen flow can re-bucket annotations
        # into the right image's snapshot via image_index. Default
        # to 0 when missing (legacy single-image posts) so old
        # payloads continue to restore cleanly.
        raw_index = entry["image_index"] || entry[:image_index]
        normalized["image_index"] = normalize_image_index(raw_index)
        out << normalized
      end

      out
    end

    # --- per-kind normalizers ---------------------------------------

    def normalize_pin(entry)
      x = clamp_pct(entry["x_pct"] || entry[:x_pct])
      y = clamp_pct(entry["y_pct"] || entry[:y_pct])
      number = positive_integer(entry["number"] || entry[:number])
      id = normalize_string(entry["id"] || entry[:id]) || "pin_#{number || rand(1_000_000)}"
      return nil if x.nil? || y.nil? || number.nil?
      out = { "id" => id, "kind" => "pin", "number" => number, "x_pct" => x, "y_pct" => y }
      note = normalize_string(entry["note"] || entry[:note])
      out["note"] = note if note
      out
    end

    def normalize_rect(entry, kind:)
      x = clamp_pct(entry["x_pct"] || entry[:x_pct])
      y = clamp_pct(entry["y_pct"] || entry[:y_pct])
      w = clamp_pct(entry["width_pct"] || entry[:width_pct])
      h = clamp_pct(entry["height_pct"] || entry[:height_pct])
      id = normalize_string(entry["id"] || entry[:id]) || "#{kind}_#{rand(1_000_000)}"
      return nil if x.nil? || y.nil? || w.nil? || h.nil?
      return nil if w <= 0 || h <= 0
      { "id" => id, "kind" => kind, "x_pct" => x, "y_pct" => y, "width_pct" => w, "height_pct" => h }
    end

    # Branch on the `shape` field — "path" routes to the Draw Area
    # variant (a closed polyline marker), anything else falls back to
    # the rect-based ellipse normalizer that's existed since v1.
    # Existing ellipse annotations (with or without an explicit
    # `shape: "ellipse"`) remain untouched.
    def normalize_area(entry, kind:)
      shape = (entry["shape"] || entry[:shape]).to_s
      if shape == "path"
        normalize_path_area(entry, kind: kind)
      else
        normalize_shape(entry, kind: kind)
      end
    end

    # Closed-area path marker for Attention / Strong Area. Points
    # array is sampled+simplified client-side; we re-validate here
    # because nothing from a network payload is trustworthy.
    def normalize_path_area(entry, kind:)
      raw_points = entry["points"] || entry[:points]
      return nil unless raw_points.is_a?(Array)

      points = []
      raw_points.each do |p|
        break if points.length >= MAX_AREA_PATH_POINTS
        next unless p.is_a?(Hash)
        x = clamp_pct(p["x_pct"] || p[:x_pct])
        y = clamp_pct(p["y_pct"] || p[:y_pct])
        next if x.nil? || y.nil?
        points << { "x_pct" => x, "y_pct" => y }
      end
      return nil if points.length < MIN_AREA_PATH_POINTS

      # Bounding-box sanity check. If the box is below threshold on
      # BOTH axes, the user probably tapped/jittered rather than
      # drew a real shape — drop it.
      xs = points.map { |pt| pt["x_pct"] }
      ys = points.map { |pt| pt["y_pct"] }
      width_pct = xs.max - xs.min
      height_pct = ys.max - ys.min
      if width_pct < MIN_AREA_PATH_DIM_PCT && height_pct < MIN_AREA_PATH_DIM_PCT
        return nil
      end

      id = normalize_string(entry["id"] || entry[:id]) || "#{kind}_#{rand(1_000_000)}"
      out = {
        "id" => id,
        "kind" => kind,
        "shape" => "path",
        "points" => points,
      }
      label = normalize_string(entry["label"] || entry[:label])
      out["label"] = label if label
      note = normalize_string(entry["note"] || entry[:note])
      out["note"] = note if note
      out
    end

    def normalize_shape(entry, kind:)
      base = normalize_rect(entry, kind: kind)
      return nil unless base
      shape = (entry["shape"] || entry[:shape]).to_s
      base["shape"] = %w[ellipse rectangle].include?(shape) ? shape : "ellipse"
      label = normalize_string(entry["label"] || entry[:label])
      base["label"] = label if label
      note = normalize_string(entry["note"] || entry[:note])
      base["note"] = note if note
      base
    end

    # Eye-path interaction modes. "stroke" is drag-to-trace (the
    # long-standing legacy behavior); "points" is click-to-add stops
    # with numbered markers. Anything unrecognized (including a
    # legacy entry with no mode at all) falls back to "stroke" so
    # old paths render identically post-migration.
    EYE_PATH_MODES = %w[stroke points].freeze
    DEFAULT_EYE_PATH_MODE = "stroke"

    def normalize_eye_path(entry)
      raw_points = entry["points"] || entry[:points]
      return nil unless raw_points.is_a?(Array)

      points = []
      raw_points.each do |p|
        break if points.length >= MAX_EYE_PATH_POINTS
        next unless p.is_a?(Hash)
        x = clamp_pct(p["x_pct"] || p[:x_pct])
        y = clamp_pct(p["y_pct"] || p[:y_pct])
        number = positive_integer(p["number"] || p[:number]) || (points.length + 1)
        next if x.nil? || y.nil?
        points << { "number" => number, "x_pct" => x, "y_pct" => y }
      end
      return nil if points.length < 2

      raw_mode = (entry["mode"] || entry[:mode]).to_s
      mode = EYE_PATH_MODES.include?(raw_mode) ? raw_mode : DEFAULT_EYE_PATH_MODE

      # Position-aware fallback id when the client didn't supply one.
      # MAX_EYE_PATH_COUNT lets multiple paths coexist in a single
      # payload, so a static default like "eye_path_1" would collide
      # via the seen_ids dedup. Random suffix mirrors the pattern
      # used by normalize_rect for crop / attention_pull / strong_area.
      id = normalize_string(entry["id"] || entry[:id]) || "eye_path_#{rand(1_000_000)}"
      out = { "id" => id, "kind" => "eye_path", "mode" => mode, "points" => points }
      assign_label(out, entry)
      note = normalize_string(entry["note"] || entry[:note])
      out["note"] = note if note
      out
    end

    # Two-endpoint arrow normalizer — used for both direction_arrow
    # and relationship_arrow. The kinds share their coordinate shape
    # and only differ in how they render in the editor and which
    # label pattern (D vs R) they use. Tiny drags (below
    # MIN_ARROW_DISTANCE_PCT) are dropped as misclicks, matching the
    # tiny-rect filter on attention pulls.
    def normalize_arrow(entry, kind:)
      x1 = clamp_pct(entry["x1_pct"] || entry[:x1_pct])
      y1 = clamp_pct(entry["y1_pct"] || entry[:y1_pct])
      x2 = clamp_pct(entry["x2_pct"] || entry[:x2_pct])
      y2 = clamp_pct(entry["y2_pct"] || entry[:y2_pct])
      return nil if x1.nil? || y1.nil? || x2.nil? || y2.nil?
      dx = x2 - x1
      dy = y2 - y1
      return nil if Math.sqrt((dx * dx) + (dy * dy)) < MIN_ARROW_DISTANCE_PCT

      id = normalize_string(entry["id"] || entry[:id]) || "#{kind}_#{rand(1_000_000)}"
      out = {
        "id" => id,
        "kind" => kind,
        "x1_pct" => x1,
        "y1_pct" => y1,
        "x2_pct" => x2,
        "y2_pct" => y2,
      }
      assign_label(out, entry)
      note = normalize_string(entry["note"] || entry[:note])
      out["note"] = note if note
      out
    end

    # Assign the label onto `out`, preserving the intentional-Skip
    # sentinel. An empty-string label ("") means the critic pressed
    # Skip on the describe popover for an eye path / arrow — the marker
    # is kept but must carry NO [E#]/[D#]/[R#] badge. It has to survive
    # the round-trip verbatim, otherwise the client treats the label as
    # merely missing and reassigns one. normalize_string("") returns
    # nil, so the sentinel is handled explicitly here.
    def assign_label(out, entry)
      raw_label = entry["label"] || entry[:label]
      if raw_label == ""
        out["label"] = ""
      else
        label = normalize_string(raw_label)
        out["label"] = label if label
      end
    end

    # --- low-level coercions ----------------------------------------

    def clamp_pct(value)
      return nil if value.nil?
      f = Float(value)
      return 0.0 if f < 0
      return 100.0 if f > 100
      f
    rescue ArgumentError, TypeError
      nil
    end

    def positive_integer(value)
      return nil if value.nil?
      i = Integer(value)
      i.positive? ? i : nil
    rescue ArgumentError, TypeError
      nil
    end
  end
end
