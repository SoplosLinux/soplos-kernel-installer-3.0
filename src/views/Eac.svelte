<script lang="ts">
  import { onMount } from "svelte";
  import { _ } from "svelte-i18n";
  import { AlertTriangle, Check, Gamepad2, RotateCcw, Trash2 } from "lucide-svelte";
  import Modal from "../components/Modal.svelte";
  import { api } from "../lib/api";
  import { busy, opsLine, runOp } from "../lib/ops";

  interface EacCheck {
    id: string;
    ok: boolean;
  }

  interface EacState {
    efi: boolean;
    configured: boolean;
    configuredLoader: string | null;
    detectedLoader: string;
    debianKernel: string | null;
    runningKernel: string;
    runningDebianKernel: boolean;
    hasNvidia: boolean;
    personalMok: boolean;
    grubSavedDefault: boolean;
    checks: EacCheck[];
  }

  const LOADERS = [
    { id: "grub", label: "GRUB" },
    { id: "systemd-boot", label: "systemd-boot" },
    { id: "limine", label: "Limine" },
  ];

  let state: EacState | null = null;
  // Empty until the loader is detected or the user picks one: never a guess.
  let selectedLoader = "";
  let dialog: "setup" | "boot" | "remove" | null = null;
  let message: { title: string; text: string } | null = null;
  // Shown when an operation ends well, so the user knows it is done.
  let done: { title: string; lines: string[] } | null = null;

  async function load() {
    try {
      const next = await api.invoke<EacState>("get_eac_state");
      state = next;
      const candidate = next.configuredLoader ?? next.detectedLoader;
      if (LOADERS.some((l) => l.id === candidate)) {
        selectedLoader = candidate;
      }
    } catch (error) {
      console.error("Failed to read EAC state", error);
    }
  }

  onMount(() => load());

  async function perform(call: () => Promise<unknown>, failTitle: string, success?: () => { title: string; lines: string[] }) {
    try {
      await runOp(call);
      if (success) done = success();
    } catch (error) {
      const text = String(error instanceof Error ? error.message : error);
      if (text !== "cancelled" && text !== "busy") {
        message = { title: failTitle, text };
      }
    }
    await load();
  }

  function setupDone(loader: string) {
    const key = loader === "grub" ? "grub" : loader === "systemd-boot" ? "systemdBoot" : "limine";
    return {
      title: $_("eac.done.setupTitle"),
      lines: [$_(`eac.done.${key}`), $_("eac.done.verify")],
    };
  }

  function requestSetup() {
    if (!state) return;
    if (!state.debianKernel || state.personalMok || !state.configured) {
      dialog = "setup";
    } else {
      void runSetup();
    }
  }

  async function runSetup() {
    dialog = null;
    const loader = selectedLoader;
    await perform(() => api.invoke("eac_setup", { loader }), $_("eac.errors.setup"), () => setupDone(loader));
  }

  async function runBoot() {
    dialog = null;
    await perform(() => api.invoke("eac_boot"), $_("eac.errors.boot"));
  }

  async function runRemove() {
    dialog = null;
    const loader = state?.configuredLoader;
    await perform(() => api.invoke("eac_remove"), $_("eac.errors.remove"), () => ({
      title: $_("eac.done.removeTitle"),
      lines: [$_("eac.done.remove"), ...(loader === "systemd-boot" ? [$_("eac.done.removeShim")] : [])],
    }));
  }

  $: passedCount = state ? state.checks.filter((c) => c.ok).length : 0;
  $: allPassed = state ? state.checks.length > 0 && passedCount === state.checks.length : false;
  $: canRebootOneShot = state
    ? state.configured && (state.configuredLoader !== "grub" || state.grubSavedDefault)
    : false;

  const primary = "px-4 py-1.5 rounded bg-primary hover:bg-primary-hover text-text-bright text-[0.82rem] font-semibold disabled:opacity-40";
  const secondary = "px-3.5 py-1.5 rounded border border-border text-[0.82rem] text-text-bright hover:bg-surface-2 disabled:opacity-40";
  const dangerBtn = "px-3.5 py-1.5 rounded border border-danger/50 text-[0.82rem] text-danger hover:bg-danger/10 disabled:opacity-40";
  const pill = "px-2 py-0.5 rounded-full text-[0.72rem] font-semibold";
</script>

{#if state}
  <div class="flex flex-col gap-3.5">
    <!-- Provisional notice + warnings -->
    <div class="flex items-start gap-3 rounded border border-primary/40 bg-primary/10 px-4 py-3">
      <Gamepad2 size={18} class="text-primary shrink-0 mt-0.5" />
      <p class="text-[0.84rem] text-text">{$_("eac.provisionalNote")}</p>
    </div>

    {#if !state.efi}
      <div class="flex items-start gap-3 rounded border border-warning/40 bg-warning/10 px-4 py-3">
        <AlertTriangle size={16} class="text-warning shrink-0 mt-0.5" />
        <p class="text-[0.84rem] text-text">{$_("eac.warnings.legacy")}</p>
      </div>
    {/if}

    {#if state.hasNvidia}
      <div class="flex items-start gap-3 rounded border border-warning/40 bg-warning/10 px-4 py-3">
        <AlertTriangle size={16} class="text-warning shrink-0 mt-0.5" />
        <p class="text-[0.84rem] text-text">{$_("eac.warnings.nvidia")}</p>
      </div>
    {/if}

    {#if !state.configured && !LOADERS.some((l) => l.id === state?.detectedLoader)}
      <div class="flex items-start gap-3 rounded border border-warning/40 bg-warning/10 px-4 py-3">
        <AlertTriangle size={16} class="text-warning shrink-0 mt-0.5" />
        <p class="text-[0.84rem] text-text">{$_("eac.warnings.unknownLoader")}</p>
      </div>
    {/if}

    {#if state.personalMok}
      <div class="flex items-start gap-3 rounded border border-warning/40 bg-warning/10 px-4 py-3">
        <AlertTriangle size={16} class="text-warning shrink-0 mt-0.5" />
        <p class="text-[0.84rem] text-text">{$_("eac.warnings.personalMok")}</p>
      </div>
    {/if}

    <!-- Status & setup -->
    <section class="rounded border border-border bg-surface p-4">
      <h3 class="text-[0.95rem] font-semibold text-text-bright mb-2.5">{$_("eac.status.title")}</h3>
      <dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-2 text-[0.85rem] mb-4">
        <dt class="text-text-muted">{$_("eac.status.mode")}</dt>
        <dd>
          <span class="{pill} {state.configured ? 'bg-primary/15 text-primary' : 'bg-surface-2 text-text'}">
            {state.configured ? $_("eac.status.configured") : $_("eac.status.notConfigured")}
          </span>
        </dd>
        <dt class="text-text-muted">{$_("eac.status.debianKernel")}</dt>
        <dd class="text-text-bright">
          {#if state.debianKernel}
            {state.debianKernel}
          {:else}
            <span class="text-warning">{$_("eac.status.missingKernel")}</span>
          {/if}
        </dd>
        <dt class="text-text-muted">{$_("eac.status.detectedLoader")}</dt>
        <dd class="text-text-bright">
          {LOADERS.find((l) => l.id === state?.detectedLoader)?.label ?? $_("eac.status.unknownLoader")}
        </dd>
      </dl>

      <div class="mb-4">
        <p class="text-[0.82rem] font-semibold text-text-bright mb-2">{$_("eac.setup.loaderLabel")}</p>
        <div class="flex flex-wrap gap-2">
          {#each LOADERS as loader (loader.id)}
            <button
              class="rounded border px-3 py-1.5 text-[0.82rem] transition-colors
                {selectedLoader === loader.id ? 'border-primary bg-primary/15 text-primary font-semibold' : 'border-border bg-surface-2/40 text-text hover:bg-surface-2'}"
              disabled={$busy}
              on:click={() => (selectedLoader = loader.id)}
            >
              {loader.label}
            </button>
          {/each}
        </div>
        {#if selectedLoader}
          <p class="text-[0.78rem] text-text-muted mt-2">
            {selectedLoader === "grub"
              ? $_("eac.setup.grubNote")
              : selectedLoader === "systemd-boot"
                ? $_("eac.setup.systemdBootNote")
                : $_("eac.setup.launcherNote")}
          </p>
        {/if}
      </div>

      <div class="flex flex-wrap items-center gap-2.5">
        <button class={primary} disabled={$busy || !state.efi || !selectedLoader} on:click={requestSetup}>
          {state.configured ? $_("eac.actions.refresh") : $_("eac.actions.setup")}
        </button>
        {#if canRebootOneShot}
          <button class="{secondary} inline-flex items-center gap-1.5" disabled={$busy} on:click={() => (dialog = "boot")}>
            <RotateCcw size={14} />{$_("eac.actions.boot")}
          </button>
        {/if}
        {#if state.configured}
          <button class="{dangerBtn} inline-flex items-center gap-1.5" disabled={$busy} on:click={() => (dialog = "remove")}>
            <Trash2 size={14} />{$_("eac.actions.remove")}
          </button>
        {/if}
      </div>

      {#if state.configured && state.configuredLoader === "grub" && !state.grubSavedDefault}
        <p class="text-[0.78rem] text-text-muted mt-2.5">{$_("eac.setup.grubManualBoot")}</p>
      {/if}

      {#if $busy && $opsLine}
        <p class="mt-3 text-[0.75rem] text-text-muted truncate">{$opsLine}</p>
      {/if}
    </section>

    <!-- Live checks in current boot -->
    <section class="rounded border border-border bg-surface p-4">
      <div class="flex items-center justify-between mb-2.5">
        <h3 class="text-[0.95rem] font-semibold text-text-bright">{$_("eac.checks.title")}</h3>
        <span class="{pill} {allPassed ? 'bg-primary/15 text-primary' : 'bg-surface-2 text-text'}">
          {passedCount}/{state.checks.length}
        </span>
      </div>
      <ul class="flex flex-col gap-1.5 text-[0.85rem]">
        {#each state.checks as item (item.id)}
          <li class="flex items-center gap-2">
            <span class={item.ok ? "text-primary" : "text-warning"}>
              {#if item.ok}<Check size={15} />{:else}<AlertTriangle size={15} />{/if}
            </span>
            <span class={item.ok ? "text-text-bright" : "text-text-muted"}>{$_(`eac.checks.${item.id}`)}</span>
          </li>
        {/each}
      </ul>
      {#if !state.runningDebianKernel}
        <p class="text-[0.78rem] text-text-muted mt-3">{$_("eac.checks.normalBootHint")}</p>
      {/if}
    </section>
  </div>
{/if}

{#if dialog === "setup"}
  <Modal
    variant="confirm"
    title={$_("eac.confirm.setupTitle")}
    confirmLabel={$_("eac.actions.setup")}
    onConfirm={runSetup}
    onClose={() => (dialog = null)}
  >
    <div class="flex flex-col gap-2 text-[0.85rem] text-text">
      <p>{$_("eac.confirm.setupBody", { values: { loader: LOADERS.find((l) => l.id === selectedLoader)?.label ?? selectedLoader } })}</p>
      {#if !state?.debianKernel}
        <p class="text-warning">{$_("eac.confirm.willInstallDebian")}</p>
      {/if}
      {#if state?.personalMok}
        <p class="text-warning">{$_("eac.warnings.personalMok")}</p>
      {/if}
    </div>
  </Modal>
{:else if dialog === "boot"}
  <Modal
    variant="confirm"
    title={$_("eac.confirm.bootTitle")}
    confirmLabel={$_("eac.actions.boot")}
    onConfirm={runBoot}
    onClose={() => (dialog = null)}
  >
    <p class="text-[0.85rem] text-text">{$_("eac.confirm.bootBody")}</p>
  </Modal>
{:else if dialog === "remove"}
  <Modal
    variant="danger"
    title={$_("eac.confirm.removeTitle")}
    confirmLabel={$_("eac.actions.remove")}
    onConfirm={runRemove}
    onClose={() => (dialog = null)}
  >
    <p class="text-[0.85rem] text-text">{$_("eac.confirm.removeBody")}</p>
  </Modal>
{/if}

{#if done}
  <Modal variant="info" title={done.title} onClose={() => (done = null)}>
    <div class="flex flex-col gap-2 text-[0.85rem] text-text">
      {#each done.lines as line}
        <p>{line}</p>
      {/each}
    </div>
  </Modal>
{/if}

{#if message}
  <Modal variant="danger" title={message.title} onClose={() => (message = null)}>
    <p class="text-[0.85rem] text-text break-words">{message.text}</p>
  </Modal>
{/if}
