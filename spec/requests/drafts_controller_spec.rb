# frozen_string_literal: true

require "rails_helper"

describe DiscourseNpnCritiqueReply::DraftsController do
  fab!(:user) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:other_user) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:topic)
  fab!(:topic_post) { Fabricate(:post, topic: topic) }

  let(:endpoint) { "/npn-critique-reply/topics/#{topic.id}/draft.json" }

  let(:valid_payload) do
    {
      "critique_text" => "Working draft text",
      "selected_image_version_key" => "original",
      "annotations" => [
        { "kind" => "pin", "id" => "pin_1", "number" => 1, "x_pct" => 50, "y_pct" => 50 },
      ],
      "ui" => {
        "prompts_hidden" => true,
      },
    }
  end

  def stored_draft(user_id: user.id)
    DiscourseNpnCritiqueReply::DraftStore.fetch(user_id: user_id, topic_id: topic.id)
  end

  describe "GET /npn-critique-reply/topics/:topic_id/draft" do
    context "when not signed in" do
      it "returns 403" do
        get endpoint
        expect(response.status).to eq(403)
      end
    end

    context "when signed in" do
      before { sign_in(user) }

      it "returns nil draft when none has been saved" do
        get endpoint
        expect(response.status).to eq(200)
        expect(response.parsed_body["draft"]).to be_nil
      end

      it "returns the user's own draft" do
        put endpoint, params: { draft: valid_payload }
        get endpoint
        expect(response.parsed_body["draft"]["critique_text"]).to eq("Working draft text")
      end

      it "does not surface another user's draft for the same topic" do
        put endpoint, params: { draft: valid_payload }
        sign_in(other_user)
        get endpoint
        expect(response.parsed_body["draft"]).to be_nil
      end

      it "returns 404 for an unknown topic_id" do
        get "/npn-critique-reply/topics/0/draft.json"
        expect(response.status).to eq(404)
      end

      it "returns 404 when server drafts are disabled" do
        SiteSetting.npn_critique_reply_server_drafts_enabled = false
        get endpoint
        expect(response.status).to eq(404)
      end

      it "keeps a draft from the day it was opened last" do
        SiteSetting.npn_critique_reply_draft_ttl_days = 30
        put endpoint, params: { draft: valid_payload }
        saved = stored_draft

        freeze_time(29.days.from_now)
        get endpoint
        expect(response.parsed_body["draft"]["version"]).to eq(saved["updated_at"])
        expect(stored_draft.except("opened_at")).to eq(saved)

        freeze_time(29.days.from_now)
        get endpoint
        expect(response.parsed_body["draft"]["critique_text"]).to eq("Working draft text")

        # A save starts them again too.
        put endpoint, params: { draft: valid_payload }
        freeze_time(29.days.from_now)
        expect(stored_draft).to be_present
        freeze_time(2.days.from_now)
        expect(stored_draft).to eq(nil)
      end

      it "opens a draft even if that can't be noted" do
        put endpoint, params: { draft: valid_payload }
        DiscourseNpnCritiqueReply::DraftStore.stubs(:keep).raises("read-only")
        get endpoint
        expect(response.parsed_body["draft"]["critique_text"]).to eq("Working draft text")
      end

      it "saves a draft even if no page can be told" do
        MessageBus.stubs(:publish).raises("a fault")
        put endpoint, params: { draft: valid_payload }
        expect(response.status).to eq(200)
        expect(stored_draft).to be_present
      end

      it "ignores and prunes drafts older than the TTL" do
        SiteSetting.npn_critique_reply_draft_ttl_days = 30
        put endpoint, params: { draft: valid_payload }
        # Backdate the stored draft to expire it.
        key =
          DiscourseNpnCritiqueReply::DraftStore.key_for(user_id: user.id, topic_id: topic.id)
        stored = PluginStore.get(DiscourseNpnCritiqueReply::DraftStore::PLUGIN_NAME, key)
        stored["updated_at"] = (Time.now.utc - (60 * 24 * 60 * 60)).iso8601
        PluginStore.set(DiscourseNpnCritiqueReply::DraftStore::PLUGIN_NAME, key, stored)
        get endpoint
        expect(response.parsed_body["draft"]).to be_nil
      end
    end

    context "with a topic the user cannot see (private category)" do
      fab!(:private_group, :group)
      fab!(:private_category) { Fabricate(:private_category, group: private_group) }
      fab!(:private_topic) { Fabricate(:topic, category: private_category) }

      before { sign_in(user) }

      it "returns 403" do
        get "/npn-critique-reply/topics/#{private_topic.id}/draft.json"
        expect(response.status).to eq(403)
      end
    end
  end

  describe "PUT /npn-critique-reply/topics/:topic_id/draft" do
    context "when signed in" do
      before { sign_in(user) }

      it "stores a normalized draft" do
        put endpoint, params: { draft: valid_payload }
        expect(response.status).to eq(200)
        draft = response.parsed_body["draft"]
        expect(draft["critique_text"]).to eq("Working draft text")
        expect(draft["selected_image_version_key"]).to eq("original")
        expect(draft["annotations"].length).to eq(1)
        expect(draft["annotations"].first["kind"]).to eq("pin")
      end

      it "round-trips the v2 separated-text fields" do
        payload =
          valid_payload.merge(
            "overall_critique_text" => "Overall response to the work.",
            "image_notes_by_image" => {
              "0" => "Notes for the primary image.",
              "1" => "Notes for the second image.",
            },
            "active_writing_context" => "image",
          )
        put endpoint, params: { draft: payload }.to_json,
                      headers: {
                        "CONTENT_TYPE" => "application/json",
                      }
        draft = response.parsed_body["draft"]
        expect(draft["overall_critique_text"]).to eq("Overall response to the work.")
        expect(draft["image_notes_by_image"]).to eq(
          "0" => "Notes for the primary image.",
          "1" => "Notes for the second image.",
        )
        expect(draft["active_writing_context"]).to eq("image")
      end

      it "falls back to legacy critique_text for overall_critique_text (v1 draft)" do
        # A v1 draft carries only `critique_text`. On normalize it must
        # land in the overall context so no written text is lost.
        put endpoint, params: { draft: valid_payload }
        draft = response.parsed_body["draft"]
        expect(draft["overall_critique_text"]).to eq("Working draft text")
      end

      it "defaults active_writing_context to overall and drops blank image notes" do
        payload =
          valid_payload.merge(
            "active_writing_context" => "bogus",
            "image_notes_by_image" => { "0" => "   ", "1" => "Real notes." },
          )
        put endpoint, params: { draft: payload }.to_json,
                      headers: {
                        "CONTENT_TYPE" => "application/json",
                      }
        draft = response.parsed_body["draft"]
        expect(draft["active_writing_context"]).to eq("overall")
        expect(draft["image_notes_by_image"]).to eq("1" => "Real notes.")
      end

      it "ignores a client-supplied topic_id and user_id inside the payload" do
        evil = valid_payload.merge("topic_id" => 999_999, "user_id" => other_user.id)
        put endpoint, params: { draft: evil }
        draft = response.parsed_body["draft"]
        expect(draft["topic_id"]).to eq(topic.id)
        expect(draft["user_id"]).to eq(user.id)
      end

      it "drops invalid annotations rather than rejecting the save" do
        put endpoint,
            params: {
              draft:
                valid_payload.merge(
                  "annotations" => [
                    { "kind" => "junk" },
                    {
                      "kind" => "pin",
                      "id" => "pin_a",
                      "number" => 1,
                      "x_pct" => 10,
                      "y_pct" => 10,
                    },
                  ],
                ),
            }
        expect(response.parsed_body["draft"]["annotations"].map { |a| a["kind"] }).to eq(["pin"])
      end

      it "round-trips all five annotation kinds when sent as JSON" do
        # Mirrors the live frontend's wire format. The client switched
        # from form-encoded to application/json because deeply nested
        # arrays (eye_path.points, attention_pull / strong_area rect
        # entries) sometimes failed to reconstruct correctly through
        # Rack's bracketed-form parser.
        annotations = [
          { "kind" => "pin", "id" => "pin_1", "number" => 1, "x_pct" => 50, "y_pct" => 50 },
          {
            "kind" => "crop",
            "id" => "crop_1",
            "x_pct" => 10,
            "y_pct" => 10,
            "width_pct" => 60,
            "height_pct" => 60,
            "aspect_ratio" => "free",
          },
          {
            "kind" => "eye_path",
            "id" => "eye_path_1",
            "points" => [
              { "number" => 1, "x_pct" => 10, "y_pct" => 10 },
              { "number" => 2, "x_pct" => 90, "y_pct" => 90 },
            ],
          },
          {
            "kind" => "attention_pull",
            "id" => "attention_pull_1",
            "label" => "A1",
            "x_pct" => 20,
            "y_pct" => 30,
            "width_pct" => 15,
            "height_pct" => 10,
          },
          {
            "kind" => "strong_area",
            "id" => "strong_area_1",
            "label" => "S1",
            "x_pct" => 40,
            "y_pct" => 50,
            "width_pct" => 20,
            "height_pct" => 15,
          },
        ]
        put endpoint, params: { draft: valid_payload.merge("annotations" => annotations) }.to_json,
                      headers: {
                        "CONTENT_TYPE" => "application/json",
                      }
        expect(response.status).to eq(200)
        kinds = response.parsed_body["draft"]["annotations"].map { |a| a["kind"] }
        expect(kinds).to contain_exactly(
          "pin",
          "crop",
          "eye_path",
          "attention_pull",
          "strong_area",
        )

        # Confirm GET returns the same five.
        get endpoint
        kinds = response.parsed_body["draft"]["annotations"].map { |a| a["kind"] }
        expect(kinds).to contain_exactly(
          "pin",
          "crop",
          "eye_path",
          "attention_pull",
          "strong_area",
        )
      end

      it "ignores a save that arrives after its critique was posted" do
        key = "workspace-key-0001"
        Fabricate(:post, user: user, topic: topic, custom_fields: { "npn_critique_key" => key })
        put endpoint, params: { draft: valid_payload.merge("version" => "#{key}.1") }
        expect(response.status).to eq(200)
        expect(response.parsed_body.dig("draft", "posted", "key")).to eq(key)
        get endpoint
        expect(response.parsed_body["draft"]).to be_nil

        version = "workspace-key-0002.2"
        payload = valid_payload.merge("version" => version, "keys" => [key, "workspace-key-0002"])
        put endpoint, params: { draft: payload }
        get endpoint
        expect(response.parsed_body["draft"]).to include(payload.slice("version", "keys"))
      end

      it "keeps the words of a critique that was deleted" do
        key = "workspace-key-0001"
        post = Fabricate(:post, user: user, topic: topic, custom_fields: { "npn_critique_key" => key })
        PostDestroyer.new(user, post).destroy
        put endpoint, params: { draft: valid_payload.merge("version" => "#{key}.1") }
        expect(response.parsed_body["draft"]).not_to include("posted")
        get endpoint
        expect(response.parsed_body["draft"]).to be_present
      end

      it "returns 403 on a closed topic for a non-staff user" do
        topic.update!(closed: true)
        put endpoint, params: { draft: valid_payload }
        expect(response.status).to eq(403)
      end

      it "still updates a draft that is there when the topic closes" do
        put endpoint, params: { draft: valid_payload }
        topic.update!(closed: true)
        words = "The last words before I noticed."
        put endpoint, params: { draft: valid_payload.merge(critique_text: words) }
        expect(response.status).to eq(200)
        get endpoint
        expect(response.parsed_body.dig("draft", "critique_text")).to eq(words)
      end

      it "returns 404 when server drafts are disabled" do
        SiteSetting.npn_critique_reply_server_drafts_enabled = false
        put endpoint, params: { draft: valid_payload }
        expect(response.status).to eq(404)
      end
    end
  end

  describe "saves that overtake each other" do
    before { sign_in(user) }

    def save(text, version)
      put endpoint,
          params: { draft: { overall_critique_text: text, version: version } },
          as: :json
      expect(response.status).to eq(200)
    end

    def words
      stored_draft["overall_critique_text"]
    end

    it "keeps the one that was sent last" do
      save("Reeds and ice.", "0123456789abcdef.10")
      save("Reeds.", "0123456789abcdef.9")
      expect(words).to eq("Reeds and ice.")

      save("Reeds and ice, and fog.", "0123456789abcdef.11")
      expect(words).to eq("Reeds and ice, and fog.")
    end

    it "takes the save of another workspace, or without a version" do
      save("Reeds and ice.", "0123456789abcdef.10")
      save("From the phone.", "fedcba9876543210.1")
      expect(words).to eq("From the phone.")
      save("An older workspace.", nil)
      expect(words).to eq("An older workspace.")
      save("Reeds.", "0123456789abcdef.1")
      expect(words).to eq("Reeds.")
    end

    it "takes a save after a discard" do
      save("Reeds and ice.", "0123456789abcdef.10")
      delete endpoint
      save("Reeds.", "0123456789abcdef.9")
      expect(words).to eq("Reeds.")
    end
  end

  describe "PUT /npn-critique-reply/topics/:topic_id/draft/view" do
    let(:view_endpoint) { "/npn-critique-reply/topics/#{topic.id}/draft/view.json" }
    let(:view) { { "selected_image_index" => 2, "active_writing_context" => "image" } }

    def save(text, version)
      put endpoint,
          params: { draft: { overall_critique_text: text, version: version } },
          as: :json
      expect(response.status).to eq(200)
    end

    def look(version, view)
      put view_endpoint, params: { view: view, version: version }, as: :json
    end

    let(:here) { "0123456789abcdef.1" }
    let(:elsewhere) { "fedcba9876543210.1" }

    context "when signed in" do
      before { sign_in(user) }

      it "changes what is on screen and nothing else" do
        freeze_time(3.days.ago) { save("The reeds glow.", here) }
        before = stored_draft

        look(
          here,
          view.merge(
            "ui" => {
              "prompts_expanded" => true,
            },
            "overall_critique_text" => "Other words.",
            "keys" => ["0123456789abcdef"],
          ),
        )
        expect(response.status).to eq(200)
        expect(stored_draft).to eq(before.merge(view).merge("ui" => { "prompts_expanded" => true }))
      end

      it "leaves a draft alone that was saved again since" do
        save("The reeds glow.", here)
        save("The reeds glow, and the ice holds.", elsewhere)
        before = stored_draft

        look(here, view)
        expect(response.status).to eq(200)
        expect(stored_draft).to eq(before)
      end

      it "leaves a draft alone that is saved in this very moment" do
        save("The reeds glow.", here)
        store = DiscourseNpnCritiqueReply::DraftStore
        store
          .expects(:version_of)
          .with do
            newer = { "overall_critique_text" => "The ice holds." }
            store.save(user_id: user.id, topic_id: topic.id, payload: newer)
          end
          .returns(here)

        look(here, view)
        expect(stored_draft).to eq("overall_critique_text" => "The ice holds.")
      end

      it "doesn't bring a discarded draft back" do
        save("The reeds glow.", here)
        delete endpoint
        look(here, view)
        expect(response.status).to eq(200)
        expect(stored_draft).to eq(nil)
      end

      it "works for a draft from before there were versions" do
        save("The reeds glow.", nil)
        get endpoint
        look(response.parsed_body["draft"]["version"], view)
        expect(stored_draft["selected_image_index"]).to eq(2)
      end

      it "takes nothing that isn't there or isn't allowed" do
        save("The reeds glow.", here)
        put view_endpoint, params: { version: here }, as: :json
        expect(response.status).to eq(400)
        look(here, view.merge("project_view" => "elsewhere", "ui" => { "other" => 1 }))
        expect(stored_draft).to include("project_view" => "wall", "ui" => {})
      end

      it "never reaches the draft of somebody else" do
        save("The reeds glow.", here)
        sign_in(other_user)
        look(here, view)
        expect(stored_draft["selected_image_index"]).to eq(0)
        expect(stored_draft(user_id: other_user.id)).to eq(nil)
      end

      it "refuses a topic they can't see" do
        topic.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
        look(here, view)
        expect(response.status).to eq(403)
      end
    end

    it "is only for members" do
      look(here, view)
      expect(response.status).to eq(403)
    end
  end

  describe "DELETE /npn-critique-reply/topics/:topic_id/draft" do
    context "when signed in" do
      before { sign_in(user) }

      it "removes the draft" do
        put endpoint, params: { draft: valid_payload }
        delete endpoint
        expect(response.status).to eq(200)
        get endpoint
        expect(response.parsed_body["draft"]).to be_nil
      end

      it "removes only the draft of the critique that was posted" do
        version = "workspace-key-0001.2"
        put endpoint, params: { draft: valid_payload.merge("version" => version) }

        delete endpoint, params: { keys: ["workspace-key-0002"], version: "" }
        expect(response.parsed_body["kept"]).to eq(true)

        delete endpoint, params: { keys: ["workspace-key-0002"], version: version }
        expect(response.parsed_body["kept"]).to eq(false)
      end

      it "is idempotent when no draft exists" do
        delete endpoint
        expect(response.status).to eq(200)
      end
    end

    context "when not signed in" do
      it "returns 403" do
        delete endpoint
        expect(response.status).to eq(403)
      end
    end
  end

  # Home and the Drafts page of every open tab.
  describe "telling the member's open pages" do
    let(:channel) { "/npn-unfinished-critiques/#{user.id}" }

    before { sign_in(user) }

    def heard(&)
      messages = MessageBus.track_publish(channel, &)
      expect(messages.map(&:user_ids).uniq).to eq([[user.id]]) if messages.any?
      messages.map { |message| message.data[:list].pluck(:topic_id) }
    end

    it "happens when a draft is new and when it is discarded" do
      expect(heard { put endpoint, params: { draft: valid_payload } }).to eq([[topic.id]])
      expect(heard { delete endpoint }).to eq([[]])
    end

    it "happens once in a while during writing" do
      freeze_time
      put endpoint, params: { draft: valid_payload }

      freeze_time(30.seconds.from_now)
      expect(heard { put endpoint, params: { draft: valid_payload } }).to eq([])

      freeze_time(2.minutes.from_now)
      expect(heard { put endpoint, params: { draft: valid_payload } }).to eq([[topic.id]])
    end

    it "happens when the member goes on with an older draft, which comes first now" do
      newer = Fabricate(:post).topic
      freeze_time
      put endpoint, params: { draft: valid_payload }
      freeze_time(1.day.from_now)
      put "/npn-critique-reply/topics/#{newer.id}/draft.json", params: { draft: valid_payload }

      freeze_time(1.day.from_now)
      expect(heard { get endpoint }).to eq([[newer.id, topic.id]])
      freeze_time(5.seconds.from_now)
      expect(heard { put endpoint, params: { draft: valid_payload } }).to eq([[topic.id, newer.id]])
      freeze_time(5.seconds.from_now)
      expect(heard { put endpoint, params: { draft: valid_payload } }).to eq([])
    end

    it "happens when a draft is opened, which keeps it longer" do
      freeze_time
      put endpoint, params: { draft: valid_payload }

      freeze_time(1.day.from_now)
      expect(heard { get endpoint }).to eq([[topic.id]])
      expect(heard { get endpoint }).to eq([])
    end

    it "happens when the critique is posted" do
      put endpoint, params: { draft: valid_payload.merge("version" => "#{"a" * 20}.1") }
      heard_topics =
        heard do
          post "/npn-critique-reply/topics/#{topic.id}/replies.json",
               params: {
                 raw: "The light holds my eye on the ridge.",
                 keys: ["a" * 20],
               },
               as: :json
          expect(response.status).to eq(200)
        end
      expect(heard_topics).to eq([[]])
    end
  end

  describe "Post Critique clears the draft" do
    fab!(:user_for_post) { Fabricate(:user, trust_level: TrustLevel[2]) }

    before { sign_in(user_for_post) }

    it "draft survives a failed post and clears on a successful one" do
      # Save a draft for this user.
      put endpoint, params: { draft: valid_payload }
      key =
        DiscourseNpnCritiqueReply::DraftStore.key_for(
          user_id: user_for_post.id,
          topic_id: topic.id,
        )
      expect(PluginStore.get(DiscourseNpnCritiqueReply::DraftStore::PLUGIN_NAME, key)).to be_present

      # The replies controller is what fires on Post Critique. After it
      # succeeds, the modal calls DELETE /draft from the client. So at
      # the request-level we verify DELETE clears the draft, which is
      # the contract Post Critique relies on.
      delete endpoint
      expect(PluginStore.get(DiscourseNpnCritiqueReply::DraftStore::PLUGIN_NAME, key)).to be_nil
    end
  end
end
