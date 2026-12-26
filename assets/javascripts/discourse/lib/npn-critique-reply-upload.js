import { ajax } from "discourse/lib/ajax";
import { answerOf } from "./npn-critique-reply-api";
import { openImpatiently } from "./npn-critique-reply-silence";

/**
 * Uploads a file through Discourse's standard endpoint. `synchronous=true` makes
 * the response carry the upload record directly instead of requiring a
 * MessageBus subscription. `upload_type=composer` selects the composer-style
 * extension whitelist + size limits. The form param was renamed from `type` to
 * `upload_type` in Discourse 3.4 (the old name is removed in 3.5). See
 * UploadsController#create.
 *
 * Fails when the upload has gone silent, however long it has been going.
 *
 * @param {File|Blob} file
 * @param {string} filename
 * @returns {Promise<object>} the upload
 */
export async function uploadFile(file, filename) {
  const formData = new FormData();
  // Safari can send a request with nothing in it when that holds a file from the
  // device, mostly on an iPhone or iPad, from an update of 26.5 until 27.3. A
  // slice of the whole file has no part in the check that goes wrong, and costs
  // no memory. Discourse's own uploads are slices too.
  // See https://bugs.webkit.org/show_bug.cgi?id=319985.
  formData.append("file", file.slice(0, file.size, file.type), filename);
  formData.append("upload_type", "composer");
  formData.append("synchronous", "true");

  return answerOf(
    await ajax("/uploads.json", {
      type: "POST",
      data: formData,
      processData: false,
      contentType: false,
      ignoreUnsent: false,
      xhr: openImpatiently,
    })
  );
}
