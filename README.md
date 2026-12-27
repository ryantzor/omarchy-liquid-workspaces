# Liquid Workspaces

A waterbending desktop switcher for the Omarchy bar, built as a fork of
Omarchy's `omarchy.workspaces` widget.

The workspace you are on wears the Water Tribe emblem. Switch desktops and water
swirls up around the old dot, whips across the bar in an arcing ribbon with
spray, and bursts around the new emblem before fading away, leaving only the
emblem at rest.

![Liquid Workspaces](preview.png)

▶ [Watch it in action in the Water Tribe showcase](https://github.com/ryantzor/omarchy-water-tribe-theme/releases/download/v1.0/water-tribe-showcase.mp4)

## Install

```bash
omarchy plugin add https://github.com/ryantzor/omarchy-liquid-workspaces --enable
```

Remove or disable the stock Workspaces widget first if it is already on your
bar, so the two do not sit side by side. The plugin defaults to the `left`
section of the bar.

## Requirements

- Omarchy 4.6+ with `omarchy-shell` (Quickshell) and Hyprland
- Python 3 is optional; it runs `herdr-attention.py` for the Herdr attention
  glow. Without Herdr the widget works normally and simply has no Herdr state
  to show.

## Settings

- `water` (default `true`) - set it to `false` in the widget settings to keep
  the plain workspace dots without the waterbending transition.
- Reduced-motion settings in Omarchy turn the water animation off.

## Remove

```bash
omarchy plugin remove ryantzor.workspaces
```

## License

MIT. Based on Omarchy's `omarchy.workspaces` widget, copyright David
Heinemeyer Hansson; waterbending transition and Water Tribe emblem by Ryan
Tuller.
