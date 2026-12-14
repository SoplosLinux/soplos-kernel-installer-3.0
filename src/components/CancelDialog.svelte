<script lang="ts">
  import { _ } from "svelte-i18n";
  import Modal from "./Modal.svelte";

  // Cancelling a build: go on, or stop it. The folder of the builds is always
  // deleted when a build ends, so there is nothing to choose about it.
  export let title: string;
  /** What cancelling does here, before the note about the folder. */
  export let text = "";
  export let onConfirm: () => void;
  export let onClose: () => void;

  const button = "px-3 py-2 rounded border border-border text-center text-[0.85rem] text-text-bright hover:bg-surface-2";
</script>

<Modal variant="warning" {title} {onClose} showFooter={false} maxWidth={620}>
  {#if text}<p class="mb-2">{text}</p>{/if}
  <p class="mb-4">{$_("cancel.question")}</p>
  <div class="grid grid-cols-2 gap-2">
    <button class={button} on:click={onClose}>{$_("build.progress.keepGoing")}</button>
    <button class="px-3 py-2 rounded bg-danger hover:bg-danger/85 text-center text-text-bright text-[0.85rem] font-semibold" on:click={onConfirm}>{$_("cancel.delete")}</button>
  </div>
</Modal>
