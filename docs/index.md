---
title: "uqf documentation"
---

<!-- The site's home page. It holds no content of its own: the documentation
     map is README.md, which is what a reader browsing the repository on
     GitHub lands on, and duplicating it here would be two copies of the same
     taxonomy to keep in step.

     Without this file Quarto has no index for the project and redirects "/"
     to the first document it rendered - alphabetically, that was
     architecture/cryptorust-discovery.html, a single-decision note as the
     front door. Sidebar order does not change that; only an index does. -->

<!-- The architecture diagram, interactive: hover a badge for what it is, click
     one to open its page. Embedded with <object>, not as an image, because a
     browser renders an <img> SVG without its hover text and links. It sits
     here, on the site's home page only, because GitHub strips <object>; the
     repository README shows the same diagram as a static image. Its source is
     diagrams/uqf-containment.d2, listed under `resources` in _quarto.yml so
     the site carries the file. -->

## Architecture

<object data="diagrams/uqf-containment.svg" type="image/svg+xml" style="width:100%;max-width:1100px" aria-label="Four nested layers, from the outside in: a real production system, uqf, TorQ or other frameworks, and pure q/kdb+, each listing its distinctive parts">
<img src="diagrams/uqf-containment.svg" alt="Four nested layers, from the outside in: a real production system, uqf, TorQ or other frameworks, and pure q/kdb+, each listing its distinctive parts">
</object>

Hover a badge to see what it is; a badge with a page opens it when clicked.

{{< include README.md >}}
