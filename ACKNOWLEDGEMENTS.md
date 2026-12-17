# Acknowledgements

<!-- Written by scripts/themes.py. Don't edit: change what it reads and run it again. -->

## Themes

Hashbrown's 55 themes are [Plannotator](https://github.com/backnotprop/plannotator)'s, taken from its source at `6caed710b` and used under its MIT licence. Counting a theme's light and dark looks apart there are 83, and in 50 of those the colours of code come from the highlighter themes Plannotator pairs them with, from [Shiki](https://github.com/shikijs/shiki) (`@shikijs/themes` 4.4.3, MIT). Hashbrown lifts a text colour that reads below 4.5:1 on its page until it does.

### Plannotator

```text
MIT License

Copyright (c) 2025 backnotprop

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Shiki

```text
MIT License

Copyright (c) 2021 Pine Wu
Copyright (c) 2023 Anthony Fu <https://github.com/antfu>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Each theme, as Plannotator credits it

The first line of the note at the top of each theme's file. A theme without one is Plannotator's own.

| Theme | Credit |
|---|---|
| Plannotator | Plannotator |
| Plannotator Graphite | Plannotator Graphite. Dark half: a near-neutral graphite tuned to stay readable |
| Plannotator Modern | Plannotator Modern. Light colors from BoardUI's free theme tokens: thanks to BoardUI |
| Simple | Simple — faithful port of the DiffKit goal-prototype palette (shadcn "neutral" base). |
| Absolutely | Plannotator |
| Adwaita | Adwaita — GNOME's design language |
| Andromeeda | Andromeeda — by EliverLara |
| Aurora X | Aurora X — by marqu3s10 |
| Ayu Dark | Ayu Dark — by dempfi |
| Caffeine | Plannotator |
| Catppuccin | Catppuccin — Mocha (dark) + Latte (light) |
| Clean Contrast | Clean Contrast — single dark-only theme |
| Code Fork | Code Fork — dark + light, based on Cursor's default themes |
| Colorblind | Colorblind — tuned for red-green color vision deficiency (protanopia / |
| Dark+ | Dark Plus — by Microsoft |
| Doom 64 | Plannotator |
| Dracula | Plannotator |
| Everforest | Everforest — by sainnhe (medium contrast, default) |
| Everforest Hard | Everforest Hard — by sainnhe (high contrast) |
| Everforest Soft | Everforest Soft — by sainnhe (low contrast) |
| GitHub | GitHub — by GitHub |
| Gruvbox | Gruvbox — by morhetz |
| Houston | Houston — by Astro |
| Kanagawa Dragon | Kanagawa Dragon — warm ash-black, muted teal accent |
| Kanagawa Lotus | Kanagawa Lotus — light variant, yellow-tan paper background |
| Kanagawa Wave | Kanagawa Wave — cool blue-purple, classic Kanagawa |
| Laserwave | LaserWave — by Jared Jones |
| Material | Material Theme — by Mattia Astorino (equinusocio) |
| Midnight | Cursor Midnight — single dark-only theme |
| Min | Min — by Miguel Solorio |
| Monokai Pro | Monokai Pro — dark only |
| Night Owl | Night Owl — by Sarah Drasner |
| Nord | Nord — by Arctic Ice Studio |
| One Dark Pro | One Dark Pro — by Binaryify |
| One Light | One Light — by Atom |
| PaulMillr | PaulMillr — terminal color scheme |
| Plastic | Plastic — by Will Stone |
| Poimandres | Poimandres — by drcmda |
| Quantum Rose | Plannotator |
| Red | Red — by Thibaut Tiberghien |
| Rosé Pine | Rosé Pine — Moon (dark) + Dawn (light) |
| Slack | Slack — dark + light |
| Snazzy Light | Snazzy Light — by Aleksandr Hovhannisyan |
| Soft Pop | Plannotator |
| Solar Dusk | Plannotator |
| Solarized | Solarized — by Ethan Schoonover |
| Synthwave '84 | Synthwave '84 — by Robb Owen |
| Terminal | Plannotator |
| Tinacious | Plannotator |
| Tokyo Night | Tokyo Night — Storm (dark) + Day (light) |
| Tokyo Night Moon | Tokyo Night Moon — folke/tokyonight.nvim "moon" (dark only) |
| Vesper | Vesper — by raunofreiberg |
| Vitesse | Vitesse — by Anthony Fu |
| Vitesse Black | Vitesse Black — by Anthony Fu |
| Neutral | Plannotator |

### Plannotator Modern: the note in its file, in full

```text
Plannotator Modern. Light colors from BoardUI's free theme tokens: thanks to BoardUI
   (https://www.boardui.com, https://github.com/BoardUI/boardui).

   Dark is the PaulMillr palette (themes/paulmillr.css: "PaulMillr — terminal color scheme"),
   every color as that theme has it but its blue, which is the light half's blue, and the greys of its quiet
   surfaces (muted, input, popover, border), which PaulMillr draws in its card's grey. The fonts stay Modern's.

   Light, set on our tokens: BoardUI's secondary surface is the ground, its full surface the
   card, its tertiary surface muted. Values are BoardUI's unless a comment says not.

   Neutrals stay hex on purpose: a hex grey has no hue, so color-mix(in oklch) with the
   blue keeps the blue's hue. `oklch(1 0 0)` has hue 0 and turns those mixes pink.

   The color values from BoardUI's free source are used under its MIT License:

   MIT License

   Copyright (c) 2026 Mertcan Dundar Esmergul (BoardUI)

   Permission is hereby granted, free of charge, to any person obtaining a copy
   of this software and associated documentation files (the "Software"), to deal
   in the Software without restriction, including without limitation the rights
   to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
   copies of the Software, and to permit persons to whom the Software is
   furnished to do so, subject to the following conditions:

   The above copyright notice and this permission notice shall be included in all
   copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
   IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
   AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
   LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
   SOFTWARE.
```

## Sparkle

Hashbrown updates itself with [Sparkle](https://sparkle-project.org) 2.10.1, which is inside the app, used under its licence:

```text
Copyright (c) 2006-2013 Andy Matuschak.
Copyright (c) 2009-2013 Elgato Systems GmbH.
Copyright (c) 2011-2014 Kornel Lesiński.
Copyright (c) 2015-2017 Mayur Pawashe.
Copyright (c) 2014 C.W. Betts.
Copyright (c) 2014 Petroules Corporation.
Copyright (c) 2014 Big Nerd Ranch.
All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

=================
EXTERNAL LICENSES
=================

bspatch.c and bsdiff.c, from bsdiff 4.3 <http://www.daemonology.net/bsdiff/>:

Copyright 2003-2005 Colin Percival
All rights reserved

Redistribution and use in source and binary forms, with or without
modification, are permitted providing that the following conditions 
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING
IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.

--

sais.c and sais.h, from sais-lite (2010/08/07) <https://sites.google.com/site/yuta256/sais>:

The sais-lite copyright is as follows:

Copyright (c) 2008-2010 Yuta Mori All Rights Reserved.

Permission is hereby granted, free of charge, to any person
obtaining a copy of this software and associated documentation
files (the "Software"), to deal in the Software without
restriction, including without limitation the rights to use,
copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following
conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE.

--

Portable C implementation of Ed25519, from https://github.com/orlp/ed25519

Copyright (c) 2015 Orson Peters <orsonpeters@gmail.com>

This software is provided 'as-is', without any express or implied warranty. In no event will the
authors be held liable for any damages arising from the use of this software.

Permission is granted to anyone to use this software for any purpose, including commercial
applications, and to alter it and redistribute it freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not claim that you wrote the
   original software. If you use this software in a product, an acknowledgment in the product
   documentation would be appreciated but is not required.

2. Altered source versions must be plainly marked as such, and must not be misrepresented as
   being the original software.

3. This notice may not be removed or altered from any source distribution.

--

SUSignatureVerifier.m:

Copyright (c) 2011 Mark Hamlin.

All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted providing that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING
IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```

## Agent icons

The marks of the coding agents on the tabs of files they open (Claude Code, OpenAI, Gemini, Grok) are from [LobeHub Icons](https://github.com/lobehub/lobe-icons), used under its licence:

```text
MIT License

Copyright (c) 2023 LobeHub

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
