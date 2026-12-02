-- interactive-diagrams.lua - embed every generated diagram as an interactive SVG
-- on the HTML site.
--
-- The docs write a diagram as an ordinary image, `![alt](../diagrams/x.svg)`,
-- so GitHub shows it while a reader browses the repository. A browser draws an
-- SVG loaded through <img> as a picture only: the hover text (<title>) and the
-- links d2 writes into it do nothing. This filter swaps each such image for an
-- <object>, which keeps them, with the <img> inside as the fallback. The
-- Markdown never changes, so GitHub keeps the static image.
--
-- Only images under a `diagrams/` directory ending in .svg are touched, and
-- only in HTML output; the revealjs deck keeps its images. The site must carry
-- the files: `resources` in _quarto.yml lists diagrams/*.svg, because Quarto
-- copies what an image references but not what an <object> does.

local function attr(text)
  return (text:gsub("&", "&amp;"):gsub('"', "&quot;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

function Image(img)
  if not FORMAT:match("html") or FORMAT:match("revealjs") then
    return nil
  end
  if not img.src:match("diagrams/[^/]+%.svg$") then
    return nil
  end
  local alt = attr(pandoc.utils.stringify(img.caption))
  local src = attr(img.src)
  return pandoc.RawInline("html", string.format(
    '<object data="%s" type="image/svg+xml" class="diagram" style="width:100%%" aria-label="%s">'
      .. '<img src="%s" alt="%s"></object>',
    src, alt, src, alt))
end
