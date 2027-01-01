@props(['icon', 'title'])
<div class="card flex flex-col items-center gap-3 py-10 text-center">
    <span class="badge size-14"><x-icon :name="$icon" size="26" /></span>
    <p class="font-display font-semibold">{{ $title }}</p>
    <div class="max-w-sm text-soft">{{ $slot }}</div>
</div>
