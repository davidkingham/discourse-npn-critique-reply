import { withPluginApi } from "discourse/lib/plugin-api";
import {
  beforeEdit,
  beforeReply,
  watchComposerRequests,
} from "../lib/npn-critique-reply-lost-answer";

// Once for every page: jQuery keeps it, also when tests start the app again.
let watching = false;

// A pre-initializer, since the post model takes callbacks only before it is
// used for the first time.
export default {
  name: "npn-critique-reply-lost-answer",

  initialize() {
    if (!watching) {
      watching = true;
      watchComposerRequests();
    }
    withPluginApi((api) => {
      api.addModelCallback?.("post", "beforeCreate", beforeReply);
      api.addModelCallback?.("post", "beforeUpdate", beforeEdit);
    });
  },
};
