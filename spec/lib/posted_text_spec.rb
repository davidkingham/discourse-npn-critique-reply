# frozen_string_literal: true

require "rails_helper"

describe DiscourseNpnCritiqueReply::PostedText do
  fab!(:post)

  let(:first_image) { "![visual notes](upload://first.jpeg)" }
  let(:second_image) { "![visual notes](upload://second.jpeg)" }
  let(:voice) { "![Voice critique|audio](upload://voice.webm)" }
  let(:example) do
    "Processing example based on the original image:\n\n![processing example](upload://example.jpeg)"
  end
  let(:overall) { "The reeds glow.\n\n- Quiet water\n  - and frost" }
  let(:payload) do
    {
      "schema_version" => 2,
      "source" => {
        "image_version_key" => "original",
      },
      "visual_output" => {
        "short_url" => "upload://first.jpeg",
      },
      "annotations" => [{ "kind" => "pin", "number" => 1, "x_pct" => 10, "y_pct" => 10 }],
      "overall_critique_text" => overall,
      "sources" => [
        {
          "image_index" => 0,
          "visual_output" => {
            "short_url" => "upload://first.jpeg",
          },
          "notes" => "[1] A bright edge.",
        },
        {
          "image_index" => 1,
          "visual_output" => {
            "short_url" => "upload://second.jpeg",
          },
          "notes" => "A calmer frame.",
        },
        { "image_index" => 2, "visual_output" => nil, "notes" => "The sky is empty." },
      ],
    }
  end
  let(:raw) { <<~MD.strip }
    #{overall}

    #{voice}

    ## Visual Notes for Image 1

    [1] A bright edge.

    #{first_image}

    ## Visual Notes for Image 2

    A calmer frame.

    #{second_image}

    ## Visual Notes for Image 3

    The sky is empty.

    #{example}
  MD

  before do
    post.custom_fields["npn_voice_note"] = { "upload" => { "short_url" => "upload://voice.webm" } }
    post.custom_fields["npn_processing_example"] = {
      "example_upload" => {
        "short_url" => "upload://example.jpeg",
      },
    }
  end

  def apply(text)
    post.raw = text
    post.custom_fields["npn_visual_notes"] = payload.deep_dup
    described_class.apply(post)
  end

  def notes(result)
    result["sources"].map { |source| source["notes"] }
  end

  it "leaves a critique alone that nobody changed" do
    expect(apply(raw)).to eq(payload)
    expect(apply(raw.gsub("\n", "\r\n"))).to eq(payload)
    expect(apply(raw.gsub("\n\n", "\n\n\n"))).to eq(payload)
    expect(apply(raw.gsub("## Visual Notes for Image 1", "Visual notes based on Image 1:"))).to eq(
      payload,
    )
    expect(apply(raw.sub("![visual notes]", "![visual notes|690x460, 50%]"))).to eq(payload)
  end

  it "leaves a critique alone that has a heading like ours in its own words" do
    payload["overall_critique_text"] = "## Visual Notes\n\nThe reeds glow."
    expect(apply(raw.sub(overall) { payload["overall_critique_text"] })).to eq(payload)
  end

  it "takes a correction from the place where it was made" do
    result =
      apply(
        raw
          .sub("The reeds glow.", "The reeds glow softly.")
          .sub("A bright edge.", "A bright edge\n\nand a dark one.")
          .sub("The sky is empty.", "The sky is wide."),
      )

    expect(result["overall_critique_text"]).to eq(overall.sub("glow.", "glow softly."))
    expect(notes(result)).to eq(
      ["[1] A bright edge\n\nand a dark one.", "A calmer frame.", "The sky is wide."],
    )
    expect(result["annotations"]).to eq(payload["annotations"])
    expect(result).not_to have_key("unplaced_changes")
    expect(post.custom_fields["npn_visual_notes"]).to eq(payload)
  end

  it "takes away what a correction took away" do
    result = apply(raw.sub("#{overall}\n\n", "").sub("A calmer frame.\n\n", ""))
    expect(result["overall_critique_text"]).to eq("")
    expect(notes(result)).to eq(["[1] A bright edge.", "", "The sky is empty."])
    expect(result).not_to have_key("unplaced_changes")
  end

  it "keeps words without a place, and says so" do
    result = apply("#{raw}\n\nEdit: I mixed up left and right.")
    expect(result["overall_critique_text"]).to eq("#{overall}\n\nEdit: I mixed up left and right.")
    expect(notes(result)).to eq(notes(payload))
    expect(result["unplaced_changes"]).to eq(true)

    result = apply(raw.sub("## Visual Notes for Image 2\n\nA calmer", "A quiet"))
    expect(result["overall_critique_text"]).to eq("#{overall}\n\nA quiet frame.")
    expect(notes(result)).to eq(["[1] A bright edge.", "", "The sky is empty."])
    expect(result["unplaced_changes"]).to eq(true)
  end

  it "says so when an image, the voice note or the example was taken out" do
    [first_image, voice, example].each do |part|
      result = apply(raw.sub(part, ""))
      expect(result["unplaced_changes"]).to eq(true)
      expect(result["overall_critique_text"].strip).to eq(overall)
      expect(notes(result)).to eq(notes(payload))
    end
  end

  it "keeps text that someone wrote beside an image" do
    result = apply(raw.sub(first_image) { "Look: #{first_image} there." })
    expect(notes(result)[0]).to eq("[1] A bright edge.\n\nLook:")
    expect(result["overall_critique_text"]).to eq("#{overall}\n\nthere.")
    expect(result["unplaced_changes"]).to eq(true)
  end

  it "reads critiques from before there were several images" do
    payload.delete("sources")
    text = "#{overall}\n\n## Visual Notes\n\n#{first_image}"
    post.custom_fields["npn_voice_note"] = post.custom_fields["npn_processing_example"] = nil
    expect(apply(text)).to eq(payload)

    result = apply(text.sub("glow.", "glow softly.").sub("Notes\n", "Notes\n\nSoft.\n"))
    expect(result["overall_critique_text"]).to eq(overall.sub("glow.", "glow softly."))
    expect(result["sources"]).to contain_exactly(
      a_hash_including("image_index" => 0, "notes" => "Soft."),
    )
  end

  it "leaves the older payloads alone, whose words are read from the post" do
    payload["schema_version"] = 1
    expect(apply("Something else.")).to eq(payload)
  end

  it "never stops a topic from loading" do
    payload["sources"] = [{ "image_index" => 0, "visual_output" => "broken" }]
    expect { apply("Something else.") }.not_to raise_error
  end
end
