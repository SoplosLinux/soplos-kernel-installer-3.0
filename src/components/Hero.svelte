<script lang="ts">
  import type { ComponentType } from "svelte";
  import { Cpu } from "lucide-svelte";

  // Fixed banner across the top of the content pane, under the window buttons,
  // matching Soplos ISO Builder 3.0. Dragging it moves the window.
  export let title: string;
  export let description: string = "";
  export let icon: ComponentType;
  export let chip: string = "";
</script>

<div
  class="shrink-0 px-7 pt-12 pb-5 min-h-[176px] flex items-end border-b border-border"
  style="background-color: #141416;
    background-image:
      linear-gradient(to right, #141416 0%, transparent 18%, transparent 82%, #141416 100%),
      linear-gradient(rgba(20, 20, 22, 0.5), rgba(20, 20, 22, 0.92)),
      url('/assets/hero/kernel-installer-background.jpg');
    background-size: 100% 100%, 100% 100%, clamp(780px, 72%, 980px) auto;
    background-position: center, center, center 58%;
    background-repeat: no-repeat;"
  data-tauri-drag-region
>
  <div class="flex items-center gap-4 w-full" data-tauri-drag-region>
    <div class="w-[46px] h-[46px] rounded-lg grid place-items-center bg-white/15 text-white shrink-0">
      <svelte:component this={icon} size={23} />
    </div>
    <div class="min-w-0" data-tauri-drag-region>
      <div class="flex flex-wrap items-center gap-2.5" data-tauri-drag-region>
        <h2 class="text-[1.4rem] font-bold text-white drop-shadow-sm" data-tauri-drag-region>{title}</h2>
        {#if chip}
          <span class="inline-flex items-center gap-1.5 rounded-full border border-primary/50 bg-black/45 px-2.5 py-0.5 text-[0.75rem] text-primary">
            <Cpu size={12} />{chip}
          </span>
        {/if}
      </div>
      {#if description}
        <p class="text-[0.84rem] text-white/85 drop-shadow-sm mt-1" data-tauri-drag-region>{description}</p>
      {/if}
    </div>
  </div>
</div>
