const wait = ms => new Promise(resolve => setTimeout(resolve, ms))

const debounce = (f, wait, immediate) => {
    let timeout
    return (...args) => {
        const later = () => {
            timeout = null
            if (!immediate) f(...args)
        }
        const callNow = immediate && !timeout
        if (timeout) clearTimeout(timeout)
        timeout = setTimeout(later, wait)
        if (callNow) f(...args)
    }
}

// 翻页收尾用三次缓出：起步快、尾段稳稳停住，不做拖沓的减速。
const easeOutCubic = x => 1 - (1 - x) ** 3

// 手势速度：只取最近 ~140ms 的采样做平均，单帧抖动不被当成「甩」。
const gestureVelocity = samples => {
    if (!samples.length) return 0
    const last = samples[samples.length - 1]
    const recent = samples.filter(s => s.t >= last.t - 140)
    const first = recent[0] ?? samples[0]
    const dt = last.t - first.t
    return dt > 0 ? (first.x - last.x) / dt : 0
}

// collapsed range doesn't return client rects sometimes (or always?)
// try make get a non-collapsed range or element
const uncollapse = range => {
    if (!range?.collapsed) return range
    const { endOffset, endContainer } = range
    if (endContainer.nodeType === 1) {
        const node = endContainer.childNodes[endOffset]
        if (node?.nodeType === 1) return node
        return endContainer
    }
    if (endOffset + 1 < endContainer.length) range.setEnd(endContainer, endOffset + 1)
    else if (endOffset > 1) range.setStart(endContainer, endOffset - 1)
    else return endContainer.parentNode
    return range
}

const makeRange = (doc, node, start, end = start) => {
    const range = doc.createRange()
    range.setStart(node, start)
    range.setEnd(node, end)
    return range
}

// use binary search to find an offset value in a text node
const bisectNode = (doc, node, cb, start = 0, end = node.nodeValue.length) => {
    if (end - start === 1) {
        const result = cb(makeRange(doc, node, start), makeRange(doc, node, end))
        return result < 0 ? start : end
    }
    const mid = Math.floor(start + (end - start) / 2)
    const result = cb(makeRange(doc, node, start, mid), makeRange(doc, node, mid, end))
    return result < 0 ? bisectNode(doc, node, cb, start, mid)
        : result > 0 ? bisectNode(doc, node, cb, mid, end) : mid
}

const { SHOW_ELEMENT, SHOW_TEXT, SHOW_CDATA_SECTION,
    FILTER_ACCEPT, FILTER_REJECT, FILTER_SKIP } = NodeFilter

const filter = SHOW_ELEMENT | SHOW_TEXT | SHOW_CDATA_SECTION

// needed cause there seems to be a bug in `getBoundingClientRect()` in Firefox
// where it fails to include rects that have zero width and non-zero height
// (CSSOM spec says "rectangles [...] of which the height or width is not zero")
// which makes the visible range include an extra space at column boundaries
const getBoundingClientRect = target => {
    let top = Infinity, right = -Infinity, left = Infinity, bottom = -Infinity
    for (const rect of target.getClientRects()) {
        left = Math.min(left, rect.left)
        top = Math.min(top, rect.top)
        right = Math.max(right, rect.right)
        bottom = Math.max(bottom, rect.bottom)
    }
    return new DOMRect(left, top, right - left, bottom - top)
}

const getVisibleRange = (doc, start, end, mapRect) => {
    // first get all visible nodes
    const acceptNode = node => {
        const name = node.localName?.toLowerCase()
        // ignore all scripts, styles, and their children
        if (name === 'script' || name === 'style') return FILTER_REJECT
        if (node.nodeType === 1) {
            const { left, right } = mapRect(node.getBoundingClientRect())
            // no need to check child nodes if it's completely out of view
            if (right < start || left > end) return FILTER_REJECT
            // elements must be completely in view to be considered visible
            // because you can't specify offsets for elements
            if (left >= start && right <= end) return FILTER_ACCEPT
            // TODO: it should probably allow elements that do not contain text
            // because they can exceed the whole viewport in both directions
            // especially in scrolled mode
        } else {
            // ignore empty text nodes
            if (!node.nodeValue?.trim()) return FILTER_SKIP
            // create range to get rect
            const range = doc.createRange()
            range.selectNodeContents(node)
            const { left, right } = mapRect(range.getBoundingClientRect())
            // it's visible if any part of it is in view
            if (right >= start && left <= end) return FILTER_ACCEPT
        }
        return FILTER_SKIP
    }
    const walker = doc.createTreeWalker(doc.body, filter, { acceptNode })
    const nodes = []
    for (let node = walker.nextNode(); node; node = walker.nextNode())
        nodes.push(node)

    // we're only interested in the first and last visible nodes
    const from = nodes[0] ?? doc.body
    const to = nodes[nodes.length - 1] ?? from

    // find the offset at which visibility changes
    const startOffset = from.nodeType === 1 ? 0
        : bisectNode(doc, from, (a, b) => {
            const p = mapRect(getBoundingClientRect(a))
            const q = mapRect(getBoundingClientRect(b))
            if (p.right < start && q.left > start) return 0
            return q.left > start ? -1 : 1
        })
    const endOffset = to.nodeType === 1 ? 0
        : bisectNode(doc, to, (a, b) => {
            const p = mapRect(getBoundingClientRect(a))
            const q = mapRect(getBoundingClientRect(b))
            if (p.right < end && q.left > end) return 0
            return q.left > end ? -1 : 1
        })

    const range = doc.createRange()
    range.setStart(from, startOffset)
    range.setEnd(to, endOffset)
    return range
}

const selectionIsBackward = sel => {
    const range = document.createRange()
    range.setStart(sel.anchorNode, sel.anchorOffset)
    range.setEnd(sel.focusNode, sel.focusOffset)
    return range.collapsed
}

const setSelectionTo = (target, collapse) => {
    let range
    if (target.startContainer) range = target.cloneRange()
    else if (target.nodeType) {
        range = document.createRange()
        range.selectNode(target)
    }
    if (range) {
        const sel = range.startContainer.ownerDocument.defaultView.getSelection()
        if (sel) {
            sel.removeAllRanges()
            if (collapse === -1) range.collapse(true)
            else if (collapse === 1) range.collapse()
            sel.addRange(range)
        }
    }
}

const getDirection = doc => {
    const { defaultView } = doc
    const { writingMode, direction } = defaultView.getComputedStyle(doc.body)
    const vertical = writingMode === 'vertical-rl'
        || writingMode === 'vertical-lr'
    const rtl = doc.body.dir === 'rtl'
        || direction === 'rtl'
        || doc.documentElement.dir === 'rtl'
    return { vertical, rtl }
}

const getBackground = doc => {
    const bodyStyle = doc.defaultView.getComputedStyle(doc.body)
    return bodyStyle.backgroundColor === 'rgba(0, 0, 0, 0)'
        && bodyStyle.backgroundImage === 'none'
        ? doc.defaultView.getComputedStyle(doc.documentElement).background
        : bodyStyle.background
}

const makeMarginals = (length, part) => Array.from({ length }, () => {
    const div = document.createElement('div')
    const child = document.createElement('div')
    div.append(child)
    child.setAttribute('part', part)
    return div
})

const setStylesImportant = (el, styles) => {
    const { style } = el
    for (const [k, v] of Object.entries(styles)) style.setProperty(k, v, 'important')
}

class View {
    #observer = new ResizeObserver(() => this.expand())
    #element = document.createElement('div')
    #iframe = document.createElement('iframe')
    #contentRange = document.createRange()
    #overlayer
    #vertical = false
    #rtl = false
    #column = true
    #size
    #layout = {}
    constructor({ container, onExpand }) {
        this.container = container
        this.onExpand = onExpand
        this.#iframe.setAttribute('part', 'filter')
        this.#element.append(this.#iframe)
        Object.assign(this.#element.style, {
            boxSizing: 'content-box',
            position: 'relative',
            overflow: 'hidden',
            flex: '0 0 auto',
            width: '100%', height: '100%',
            display: 'flex',
            justifyContent: 'center',
            alignItems: 'center',
        })
        Object.assign(this.#iframe.style, {
            overflow: 'hidden',
            border: '0',
            display: 'none',
            width: '100%', height: '100%',
        })
        // `allow-scripts` is needed for events because of WebKit bug
        // https://bugs.webkit.org/show_bug.cgi?id=218086
        this.#iframe.setAttribute('sandbox', 'allow-same-origin allow-scripts')
        this.#iframe.setAttribute('scrolling', 'no')
    }
    get element() {
        return this.#element
    }
    get document() {
        return this.#iframe.contentDocument
    }
    async load(src, afterLoad, beforeRender) {
        if (typeof src !== 'string') throw new Error(`${src} is not string`)
        return new Promise(resolve => {
            this.#iframe.addEventListener('load', () => {
                // 章节文档的回调（注入样式/派发 load 事件）一旦抛错，绝不能把
                // resolve 吞掉——那会让 #locked 永远为真，整本书再也翻不动。
                try {
                    const doc = this.document
                    afterLoad?.(doc)

                    // it needs to be visible for Firefox to get computed style
                    this.#iframe.style.display = 'block'
                    const { vertical, rtl } = getDirection(doc)
                    const background = getBackground(doc)
                    this.#iframe.style.display = 'none'

                    this.#vertical = vertical
                    this.#rtl = rtl

                    this.#contentRange.selectNodeContents(doc.body)
                    const layout = beforeRender?.({ vertical, rtl, background })
                    this.#iframe.style.display = 'block'
                    this.render(layout)
                    this.#observer.observe(doc.body)

                    // the resize observer above doesn't work in Firefox
                    // (see https://bugzilla.mozilla.org/show_bug.cgi?id=1832939)
                    // until the bug is fixed we can at least account for font load
                    doc.fonts.ready.then(() => this.expand()).catch(() => {})
                } catch (e) {
                    console.warn(e)
                }
                resolve()
            }, { once: true })
            this.#iframe.src = src
        })
    }
    render(layout) {
        if (!layout) return
        this.#column = layout.flow !== 'scrolled'
        this.#layout = layout
        if (this.#column) this.columnize(layout)
        else this.scrolled(layout)
    }
    scrolled({ gap, columnWidth }) {
        const vertical = this.#vertical
        const doc = this.document
        setStylesImportant(doc.documentElement, {
            'box-sizing': 'border-box',
            'padding': vertical ? `${gap}px 0` : `0 ${gap}px`,
            'column-width': 'auto',
            'height': 'auto',
            'width': 'auto',
        })
        setStylesImportant(doc.body, {
            [vertical ? 'max-height' : 'max-width']: `${columnWidth}px`,
            'margin': 'auto',
        })
        this.setImageSize()
        this.expand()
    }
    columnize({ width, height, gap, columnWidth }) {
        const vertical = this.#vertical
        this.#size = vertical ? height : width

        const doc = this.document
        setStylesImportant(doc.documentElement, {
            'box-sizing': 'border-box',
            'column-width': `${Math.trunc(columnWidth)}px`,
            'column-gap': `${gap}px`,
            'column-fill': 'auto',
            ...(vertical
                ? { 'width': `${width}px` }
                : { 'height': `${height}px` }),
            'padding': vertical ? `${gap / 2}px 0` : `0 ${gap / 2}px`,
            'overflow': 'hidden',
            // force wrap long words
            'overflow-wrap': 'break-word',
            // reset some potentially problematic props
            'position': 'static', 'border': '0', 'margin': '0',
            'max-height': 'none', 'max-width': 'none',
            'min-height': 'none', 'min-width': 'none',
            // fix glyph clipping in WebKit
            '-webkit-line-box-contain': 'block glyphs replaced',
        })
        setStylesImportant(doc.body, {
            'max-height': 'none',
            'max-width': 'none',
            'margin': '0',
        })
        this.setImageSize()
        this.expand()
    }
    setImageSize() {
        const { width, height, margin } = this.#layout
        const vertical = this.#vertical
        const doc = this.document
        for (const el of doc.body.querySelectorAll('img, svg, video')) {
            // preserve max size if they are already set
            const { maxHeight, maxWidth } = doc.defaultView.getComputedStyle(el)
            setStylesImportant(el, {
                'max-height': vertical
                    ? (maxHeight !== 'none' && maxHeight !== '0px' ? maxHeight : '100%')
                    : `${height - margin * 2}px`,
                'max-width': vertical
                    ? `${width - margin * 2}px`
                    : (maxWidth !== 'none' && maxWidth !== '0px' ? maxWidth : '100%'),
                'object-fit': 'contain',
                'page-break-inside': 'avoid',
                'break-inside': 'avoid',
                'box-sizing': 'border-box',
            })
        }
    }
    expand() {
        const { documentElement } = this.document
        if (this.#column) {
            const side = this.#vertical ? 'height' : 'width'
            const otherSide = this.#vertical ? 'width' : 'height'
            const contentRect = this.#contentRange.getBoundingClientRect()
            const rootRect = documentElement.getBoundingClientRect()
            // offset caused by column break at the start of the page
            // which seem to be supported only by WebKit and only for horizontal writing
            const contentStart = this.#vertical ? 0
                : this.#rtl ? rootRect.right - contentRect.right : contentRect.left - rootRect.left
            const contentSize = contentStart + contentRect[side]
            const pageCount = Math.ceil(contentSize / this.#size)
            const expandedSize = pageCount * this.#size
            this.#element.style.padding = '0'
            this.#iframe.style[side] = `${expandedSize}px`
            this.#element.style[side] = `${expandedSize + this.#size * 2}px`
            this.#iframe.style[otherSide] = '100%'
            this.#element.style[otherSide] = '100%'
            documentElement.style[side] = `${this.#size}px`
            if (this.#overlayer) {
                this.#overlayer.element.style.margin = '0'
                this.#overlayer.element.style.left = this.#vertical ? '0' : `${this.#size}px`
                this.#overlayer.element.style.top = this.#vertical ? `${this.#size}px` : '0'
                this.#overlayer.element.style[side] = `${expandedSize}px`
                this.#overlayer.redraw()
            }
        } else {
            const side = this.#vertical ? 'width' : 'height'
            const otherSide = this.#vertical ? 'height' : 'width'
            const contentSize = documentElement.getBoundingClientRect()[side]
            const expandedSize = contentSize
            const { margin } = this.#layout
            const padding = this.#vertical ? `0 ${margin}px` : `${margin}px 0`
            this.#element.style.padding = padding
            this.#iframe.style[side] = `${expandedSize}px`
            this.#element.style[side] = `${expandedSize}px`
            this.#iframe.style[otherSide] = '100%'
            this.#element.style[otherSide] = '100%'
            if (this.#overlayer) {
                this.#overlayer.element.style.margin = padding
                this.#overlayer.element.style.left = '0'
                this.#overlayer.element.style.top = '0'
                this.#overlayer.element.style[side] = `${expandedSize}px`
                this.#overlayer.redraw()
            }
        }
        this.onExpand()
    }
    set overlayer(overlayer) {
        this.#overlayer = overlayer
        this.#element.append(overlayer.element)
    }
    get overlayer() {
        return this.#overlayer
    }
    destroy() {
        if (this.document) this.#observer.unobserve(this.document.body)
    }
}

// NOTE: everything here assumes the so-called "negative scroll type" for RTL
export class Paginator extends HTMLElement {
    static observedAttributes = [
        'flow', 'gap', 'margin',
        'max-inline-size', 'max-block-size', 'max-column-count',
    ]
    #root = this.attachShadow({ mode: 'closed' })
    #observer = new ResizeObserver(() => this.render())
    #top
    #background
    #container
    #header
    #footer
    #view
    #vertical = false
    #rtl = false
    #margin = 0
    #index = -1
    #anchor = 0 // anchor view to a fraction (0-1), Range, or Element
    #justAnchored = false
    #locked = false // while true, prevent any further navigation
    #styles
    #styleMap = new WeakMap()
    #mediaQuery = matchMedia('(prefers-color-scheme: dark)')
    #mediaQueryListener
    #scrollBounds
    #touchState
    #touchScrolled
    // load() 失败的章（spine 指向缺失/损坏文件）：翻页时跳过，避免卡死在同一页。
    // 值 = 记录时间戳。只冷却一小段时间，过期允许重试：一章因内存紧张等临时原因
    // 加载失败时，不至于把前后整段都锁死到重启阅读页。
    #broken = new Map()
    // 切章加载期间的滑动方向：解锁后补做，不静默吞掉这次翻页。
    #pendingTurn = 0
    // 是否正在加载新章（旧页仍可见）。此时到达的补滑直接忽略，避免连跳两章。
    #sectionLoading = false
    // 滚动模式起手信息：只有章末/章首再拖才切章。
    #scrollTouch
    #lastVisibleRange
    #animToken = 0 // 每次新的滚动动画/手势递增，旧动画据此自行让位
    #edgeL
    #edgeR
    constructor() {
        super()
        this.#root.innerHTML = `<style>
        :host {
            display: block;
            container-type: size;
        }
        :host, #top {
            box-sizing: border-box;
            position: relative;
            overflow: hidden;
            width: 100%;
            height: 100%;
        }
        #top {
            --_gap: var(--reader-gap, 7%);
            --_margin: 48px;
            --_max-inline-size: 720px;
            --_max-block-size: 1440px;
            --_max-column-count: 2;
            --_max-column-count-portrait: 1;
            --_max-column-count-spread: var(--_max-column-count);
            --_half-gap: calc(var(--_gap) / 2);
            --_max-width: calc(var(--_max-inline-size) * var(--_max-column-count-spread));
            --_max-height: var(--_max-block-size);
            display: grid;
            grid-template-columns:
                minmax(var(--_half-gap), 1fr)
                var(--_half-gap)
                minmax(0, calc(var(--_max-width) - var(--_gap)))
                var(--_half-gap)
                minmax(var(--_half-gap), 1fr);
            grid-template-rows:
                minmax(var(--_margin), 1fr)
                minmax(0, var(--_max-height))
                minmax(var(--_margin), 1fr);
            &.vertical {
                --_max-column-count-spread: var(--_max-column-count-portrait);
                --_max-width: var(--_max-block-size);
                --_max-height: calc(var(--_max-inline-size) * var(--_max-column-count-spread));
            }
            @container (orientation: portrait) {
                & {
                    --_max-column-count-spread: var(--_max-column-count-portrait);
                }
                &.vertical {
                    --_max-column-count-spread: var(--_max-column-count);
                }
            }
        }
        #background {
            grid-column: 1 / -1;
            grid-row: 1 / -1;
        }
        #container {
            grid-column: 2 / 5;
            grid-row: 2;
            overflow: hidden;
        }
        :host([flow="scrolled"]) #container {
            grid-column: 1 / -1;
            grid-row: 1 / -1;
            overflow: auto;
        }
        #header {
            grid-column: 3 / 4;
            grid-row: 1;
        }
        #footer {
            grid-column: 3 / 4;
            grid-row: 3;
            align-self: end;
        }
        #header, #footer {
            display: grid;
            height: var(--_margin);
        }
        /* 翻页接缝：拖动时在进入方向露出一道很轻的阴影，暗示前后页层次。
           颜色沿用主题（--reader-edge 由阅读页按明暗主题注入），不加厚。
        */
        #edges {
            grid-column: 2 / 5;
            grid-row: 2;
            position: relative;
            pointer-events: none;
        }
        :host([flow="scrolled"]) #edges { display: none; }
        #edge-l, #edge-r {
            position: absolute;
            top: 0;
            bottom: 0;
            width: 20px;
            opacity: 0;
            transition: opacity 120ms linear;
        }
        #edge-l {
            left: 0;
            background: linear-gradient(to right,
                var(--reader-edge, rgba(0, 0, 0, .05)), transparent);
        }
        #edge-r {
            right: 0;
            background: linear-gradient(to left,
                var(--reader-edge, rgba(0, 0, 0, .05)), transparent);
        }
        :is(#header, #footer) > * {
            display: flex;
            align-items: center;
            min-width: 0;
        }
        :is(#header, #footer) > * > * {
            width: 100%;
            overflow: hidden;
            white-space: nowrap;
            text-overflow: ellipsis;
            text-align: center;
            font-size: .75em;
            opacity: .6;
        }
        </style>
        <div id="top">
            <div id="background" part="filter"></div>
            <div id="header"></div>
            <div id="container"></div>
            <div id="edges"><div id="edge-l"></div><div id="edge-r"></div></div>
            <div id="footer"></div>
        </div>
        `

        this.#top = this.#root.getElementById('top')
        this.#background = this.#root.getElementById('background')
        this.#container = this.#root.getElementById('container')
        this.#edgeL = this.#root.getElementById('edge-l')
        this.#edgeR = this.#root.getElementById('edge-r')
        this.#header = this.#root.getElementById('header')
        this.#footer = this.#root.getElementById('footer')

        this.#observer.observe(this.#container)
        this.#container.addEventListener('scroll', () => this.dispatchEvent(new Event('scroll')))
        this.#container.addEventListener('scroll', debounce(() => {
            if (this.scrolled) {
                if (this.#justAnchored) this.#justAnchored = false
                else this.#afterScroll('scroll')
            }
        }, 250))

        const opts = { passive: false }
        const cancelTouch = this.#onTouchCancel.bind(this)
        this.addEventListener('touchstart', this.#onTouchStart.bind(this), opts)
        this.addEventListener('touchmove', this.#onTouchMove.bind(this), opts)
        this.addEventListener('touchend', this.#onTouchEnd.bind(this))
        this.addEventListener('touchcancel', cancelTouch)
        this.addEventListener('load', ({ detail: { doc } }) => {
            doc.addEventListener('touchstart', this.#onTouchStart.bind(this), opts)
            doc.addEventListener('touchmove', this.#onTouchMove.bind(this), opts)
            doc.addEventListener('touchend', this.#onTouchEnd.bind(this))
            doc.addEventListener('touchcancel', cancelTouch)
        })

        this.addEventListener('relocate', ({ detail }) => {
            if (detail.reason === 'selection') setSelectionTo(this.#anchor, 0)
            else if (detail.reason === 'navigation') {
                if (this.#anchor === 1) setSelectionTo(detail.range, 1)
                else if (typeof this.#anchor === 'number')
                    setSelectionTo(detail.range, -1)
                else setSelectionTo(this.#anchor, -1)
            }
        })
        const checkPointerSelection = debounce((range, sel) => {
            if (!sel.rangeCount) return
            const selRange = sel.getRangeAt(0)
            const backward = selectionIsBackward(sel)
            if (backward && selRange.compareBoundaryPoints(Range.START_TO_START, range) < 0)
                this.prev()
            else if (!backward && selRange.compareBoundaryPoints(Range.END_TO_END, range) > 0)
                this.next()
        }, 700)
        this.addEventListener('load', ({ detail: { doc } }) => {
            let isPointerSelecting = false
            doc.addEventListener('pointerdown', () => isPointerSelecting = true)
            doc.addEventListener('pointerup', () => isPointerSelecting = false)
            let isKeyboardSelecting = false
            doc.addEventListener('keydown', () => isKeyboardSelecting = true)
            doc.addEventListener('keyup', () => isKeyboardSelecting = false)
            doc.addEventListener('selectionchange', () => {
                if (this.scrolled) return
                const range = this.#lastVisibleRange
                if (!range) return
                const sel = doc.getSelection()
                if (!sel.rangeCount) return
                if (isPointerSelecting && sel.type === 'Range')
                    checkPointerSelection(range, sel)
                else if (isKeyboardSelecting) {
                    const selRange = sel.getRangeAt(0).cloneRange()
                    const backward = selectionIsBackward(sel)
                    if (!backward) selRange.collapse()
                    this.#scrollToAnchor(selRange)
                }
            })
            doc.addEventListener('focusin', e => this.scrolled ? null :
                // NOTE: `requestAnimationFrame` is needed in WebKit
                requestAnimationFrame(() => this.#scrollToAnchor(e.target)))
        })

        this.#mediaQueryListener = () => {
            if (!this.#view) return
            this.#background.style.background = getBackground(this.#view.document)
        }
        this.#mediaQuery.addEventListener('change', this.#mediaQueryListener)
    }
    attributeChangedCallback(name, _, value) {
        switch (name) {
            case 'flow':
                this.render()
                break
            case 'gap':
            case 'margin':
            case 'max-block-size':
            case 'max-column-count':
                this.#top.style.setProperty('--_' + name, value)
                break
            case 'max-inline-size':
                // needs explicit `render()` as it doesn't necessarily resize
                this.#top.style.setProperty('--_' + name, value)
                this.render()
                break
        }
    }
    open(book) {
        this.bookDir = book.dir
        this.sections = book.sections
        book.transformTarget?.addEventListener('data', ({ detail }) => {
            if (detail.type !== 'text/css') return
            const w = innerWidth
            const h = innerHeight
            detail.data = Promise.resolve(detail.data).then(data => data
                // unprefix as most of the props are (only) supported unprefixed
                .replace(/(?<=[{\s;])-epub-/gi, '')
                // replace vw and vh as they cause problems with layout
                .replace(/(\d*\.?\d+)vw/gi, (_, d) => parseFloat(d) * w / 100 + 'px')
                .replace(/(\d*\.?\d+)vh/gi, (_, d) => parseFloat(d) * h / 100 + 'px')
                // `page-break-*` unsupported in columns; replace with `column-break-*`
                .replace(/page-break-(after|before|inside)\s*:/gi, (_, x) =>
                    `-webkit-column-break-${x}:`)
                .replace(/break-(after|before|inside)\s*:\s*(avoid-)?page/gi, (_, x, y) =>
                    `break-${x}: ${y ?? ''}column`))
        })
    }
    // 新建一帧并接管渲染，但**不移除旧帧**：切章要先等新章在容器里排版完成，
    // 再把旧帧摘掉。这样加载期间用户看到的仍是当前页——不闪白、不冻屏，
    // 触摸事件也照常投递（旧帧在，容器始终有可命中的内容）。
    #createView() {
        const old = this.#view
        let view
        view = new View({
            container: this,
            // 旧帧在卸载前的 ResizeObserver 仍可能回调，只认当前帧的锚点重置。
            onExpand: () => {
                if (this.#view === view) this.#scrollToAnchor(this.#anchor)
            },
        })
        this.#view = view
        this.#container.append(view.element)
        return { view, old }
    }
    #beforeRender({ vertical, rtl, background }) {
        this.#vertical = vertical
        this.#rtl = rtl
        this.#top.classList.toggle('vertical', vertical)

        // set background to `doc` background
        // this is needed because the iframe does not fill the whole element
        this.#background.style.background = background

        const { width, height } = this.#container.getBoundingClientRect()
        const size = vertical ? height : width

        const style = getComputedStyle(this.#top)
        const maxInlineSize = parseFloat(style.getPropertyValue('--_max-inline-size'))
        const maxColumnCount = parseInt(style.getPropertyValue('--_max-column-count-spread'))
        const margin = parseFloat(style.getPropertyValue('--_margin'))
        this.#margin = margin

        const g = parseFloat(style.getPropertyValue('--_gap')) / 100
        // The gap will be a percentage of the #container, not the whole view.
        // This means the outer padding will be bigger than the column gap. Let
        // `a` be the gap percentage. The actual percentage for the column gap
        // will be (1 - a) * a. Let us call this `b`.
        //
        // To make them the same, we start by shrinking the outer padding
        // setting to `b`, but keep the column gap setting the same at `a`. Then
        // the actual size for the column gap will be (1 - b) * a. Repeating the
        // process again and again, we get the sequence
        //     x₁ = (1 - b) * a
        //     x₂ = (1 - x₁) * a
        //     ...
        // which converges to x = (1 - x) * a. Solving for x, x = a / (1 + a).
        // So to make the spacing even, we must shrink the outer padding with
        //     f(x) = x / (1 + x).
        // But we want to keep the outer padding, and make the inner gap bigger.
        // So we apply the inverse, f⁻¹ = -x / (x - 1) to the column gap.
        const gap = -g / (g - 1) * size

        const flow = this.getAttribute('flow')
        if (flow === 'scrolled') {
            // FIXME: vertical-rl only, not -lr
            this.setAttribute('dir', vertical ? 'rtl' : 'ltr')
            this.#top.style.padding = '0'
            const columnWidth = maxInlineSize

            this.heads = null
            this.feet = null
            this.#header.replaceChildren()
            this.#footer.replaceChildren()

            return { flow, margin, gap, columnWidth }
        }

        const divisor = Math.min(maxColumnCount, Math.ceil(size / maxInlineSize))
        const columnWidth = (size / divisor) - gap
        this.setAttribute('dir', rtl ? 'rtl' : 'ltr')

        const marginalDivisor = vertical
            ? Math.min(2, Math.ceil(width / maxInlineSize))
            : divisor
        const marginalStyle = {
            gridTemplateColumns: `repeat(${marginalDivisor}, 1fr)`,
            gap: `${gap}px`,
            direction: this.bookDir === 'rtl' ? 'rtl' : 'ltr',
        }
        Object.assign(this.#header.style, marginalStyle)
        Object.assign(this.#footer.style, marginalStyle)
        const heads = makeMarginals(marginalDivisor, 'head')
        const feet = makeMarginals(marginalDivisor, 'foot')
        this.heads = heads.map(el => el.children[0])
        this.feet = feet.map(el => el.children[0])
        this.#header.replaceChildren(...heads)
        this.#footer.replaceChildren(...feet)

        return { height, width, margin, gap, columnWidth }
    }
    render() {
        if (!this.#view) return
        this.#view.render(this.#beforeRender({
            vertical: this.#vertical,
            rtl: this.#rtl,
        }))
        this.#scrollToAnchor(this.#anchor)
    }
    get scrolled() {
        return this.getAttribute('flow') === 'scrolled'
    }
    get scrollProp() {
        const { scrolled } = this
        return this.#vertical ? (scrolled ? 'scrollLeft' : 'scrollTop')
            : scrolled ? 'scrollTop' : 'scrollLeft'
    }
    get sideProp() {
        const { scrolled } = this
        return this.#vertical ? (scrolled ? 'width' : 'height')
            : scrolled ? 'height' : 'width'
    }
    get size() {
        return this.#container.getBoundingClientRect()[this.sideProp]
    }
    get viewSize() {
        return this.#view.element.getBoundingClientRect()[this.sideProp]
    }
    get start() {
        return Math.abs(this.#container[this.scrollProp])
    }
    get end() {
        return this.start + this.size
    }
    get page() {
        return Math.floor(((this.start + this.end) / 2) / this.size)
    }
    get pages() {
        return Math.round(this.viewSize / this.size)
    }
    scrollBy(dx, dy) {
        const delta = this.#vertical ? dy : dx
        const element = this.#container
        const { scrollProp } = this
        const [offset, a, b] = this.#scrollBounds
        const rtl = this.#rtl
        const min = rtl ? offset - b : offset - a
        const max = rtl ? offset + a : offset + b
        element[scrollProp] = Math.max(min, Math.min(max,
            element[scrollProp] + delta))
    }
    snap(vx, vy) {
        const velocity = this.#vertical ? vy : vx
        const [offset, a, b] = this.#scrollBounds
        const { start, end, pages, size } = this
        const min = Math.abs(offset) - a
        const max = Math.abs(offset) + b
        const d = velocity * (this.#rtl ? -size : size)
        const page = Math.floor(
            Math.max(min, Math.min(max, (start + end) / 2
                + (isNaN(d) ? 0 : d))) / size)

        this.#scrollToPage(page, 'snap').then(() => {
            const dir = page <= 0 ? -1 : page >= pages - 1 ? 1 : null
            if (dir) return this.#goTo({
                index: this.#adjacentIndex(dir),
                anchor: dir < 0 ? () => 1 : () => 0,
            })
        })
    }
    #onTouchStart(e) {
        const touch = e.changedTouches?.[0]
        if (!touch || this.#touchState) return
        if (!this.sections?.length) return
        if (!this.#view) {
            // 首次打开时目标章（常见为封面）就加载失败：此时没有任何内容可拖，
            // 但松手时仍要按滑动方向去找可读的相邻章，否则整本书只能从目录跳。
            this.#touchState = {
                x: touch.screenX, y: touch.screenY,
                startX: touch.screenX, startY: touch.screenY,
                t: e.timeStamp,
                samples: [{ x: touch.screenX, t: e.timeStamp }],
                vx: 0, vy: 0,
                origin: 0, size: 0, page: 0, lastPage: 0,
                forward: 0, backward: 0, preloaded: new Set(), pinched: false,
                crossNext: false, crossPrev: false,
                noView: true,
            }
            return
        }
        if (this.scrolled) {
            // 滚动模式靠原生滚动，只有「章末继续向上 / 章首继续向下」才切章。
            const el = this.#container
            this.#scrollTouch = {
                x: touch.screenX, y: touch.screenY,
                atEnd: el.scrollTop + el.clientHeight >= el.scrollHeight - 2,
                atStart: el.scrollTop <= 1,
            }
            return
        }
        if (this.#sectionLoading) {
            // 新章正在加载、旧页还停在上一页：这次触摸只用来吃掉手势，
            // 既不拖动也不落页码。否则它会拿着旧章的页号去算新章的吸附位置，
            // 把刚切过来的章节甩到别的页上。
            this.#touchState = {
                x: touch.screenX, y: touch.screenY,
                samples: [{ x: touch.screenX, t: e.timeStamp }],
                pinched: false,
                blocked: true,
            }
            return
        }
        const { scrollProp, size, pages } = this
        const origin = this.#container[scrollProp]
        // 新手势立刻接管进行中的翻页动画：从当前视觉位置继续跟手。
        this.#animToken++
        const page = Math.round(Math.abs(origin) / size)
        const lastPage = Math.max(1, pages - 2)
        // 章末/章首若还有相邻章节，必须留出可拖动的跨章余量：
        // 只给橡皮筋时位移不足页宽的 18%，慢拖判不出「翻过去」，跨章就翻不动。
        const crossNext = page >= lastPage && this.#adjacentIndex(1) != null
        const crossPrev = page <= 1 && this.#adjacentIndex(-1) != null
        this.#touchState = {
            x: touch.screenX, y: touch.screenY,
            t: e.timeStamp,
            samples: [{ x: touch.screenX, t: e.timeStamp }],
            vx: 0, vy: 0,
            origin,
            size,
            page,
            lastPage,
            // 章内翻整页；跨章时给 0.45 页宽用于触发切章，书首/书尾仍只回弹。
            forward: page < lastPage ? size : (crossNext ? size * 0.45 : 0),
            backward: page > 1 ? size : (crossPrev ? size * 0.45 : 0),
            crossNext,
            crossPrev,
            preloaded: new Set(),
            pinched: false,
        }
        // 短章（封面/扉页/目录、前言等只有 1~2 屏的章节）每次滑动都落到章界，
        // 起手就把两侧相邻章一起预解码，缩短切章等待与「被锁住」的窗口。
        if (pages <= 4) {
            this.#preload(this.#touchState, 1)
            this.#preload(this.#touchState, -1)
        }
    }
    #onTouchMove(e) {
        if (this.scrolled) return this.#scrollTouchMove(e)
        const state = this.#touchState
        if (!state) return
        if (state.blocked) {
            // 新章加载中：只吃掉手势，避免浏览器把这次滑动当点按/滚动。
            if (e.cancelable) e.preventDefault()
            return
        }
        if (state.pinched) return
        state.pinched = globalThis.visualViewport.scale > 1
        if (state.pinched) return
        if (e.touches.length > 1) {
            if (this.#touchScrolled) e.preventDefault()
            return
        }
        e.preventDefault()
        const touch = e.changedTouches[0]
        const x = touch.screenX, y = touch.screenY
        const dx = state.x - x, dy = state.y - y
        const dt = e.timeStamp - state.t
        state.x = x
        state.y = y
        state.t = e.timeStamp
        if (dt > 0) {
            state.vx = dx / dt
            state.vy = dy / dt
        }
        state.samples.push({ x, t: e.timeStamp })
        while (state.samples.length > 6 && state.samples[0].t < e.timeStamp - 260)
            state.samples.shift()
        if (state.noView) return
        this.#touchScrolled = true
        this.#dragTo(dx, dy)
    }
    // 滚动模式：单屏内容（封面/扉页图）没有任何可滚动量，若不接管这里就会
    // 彻底卡住，只能从目录跳走。达到章末/章首后继续拖动即切到相邻章。
    #scrollTouchMove(e) {
        const state = this.#scrollTouch
        if (!state) return
        const touch = e.changedTouches?.[0]
        if (!touch) return
        const dy = state.y - touch.screenY
        const dx = state.x - touch.screenX
        if (Math.abs(dy) < 48 || Math.abs(dx) > Math.abs(dy)) return
        const dir = dy > 0 ? 1 : -1
        if (dir > 0 ? !state.atEnd : !state.atStart) return
        if (this.#adjacentIndex(dir) == null) return
        this.#scrollTouch = null
        if (dir > 0) this.next()
        else this.prev()
    }
    #onTouchEnd(e) {
        this.#touchScrolled = false
        this.#scrollTouch = null
        const state = this.#touchState
        this.#touchState = null
        if (!state || state.pinched) {
            this.#setEdge(0)
            return
        }
        if (state.blocked) {
            // 新章加载中的手势：不落页码，交给那次切章决定位置。
            this.#setEdge(0)
            return
        }
        if (state.noView) {
            // 没有可显示内容（首章加载失败）：按主滑动方向切到最近的可用章。
            const dx = state.x - state.startX
            const dy = state.y - state.startY
            const dist = Math.abs(dx) >= Math.abs(dy) ? dx : dy
            if (Math.abs(dist) >= 40) {
                if (dist < 0) this.next()
                else this.prev()
            }
            return
        }
        if (this.scrolled) return

        const { scrollProp, size } = this
        const sign = this.#rtl ? -1 : 1
        // 页面前进方向为正：位移与速度都换算到「是否向下一页」。
        const moved = (this.#container[scrollProp] - state.origin) * sign
        const flingV = gestureVelocity(state.samples) * sign

        // 判定：拖过 18% 页宽，或速度 ≥ 420px/s 且确有位移，才算翻过去。
        // 章界可拖动量被压到 0.45 页，慢速拖动很容易被判回弹，看起来像「翻不过去」，
        // 因此朝相邻章方向时把距离阈值放宽到 10%。
        const cross = moved > 0 ? state.crossNext : state.crossPrev
        const byDistance = Math.abs(moved) >= size * (cross ? 0.10 : 0.18)
        const byVelocity = Math.abs(flingV) >= 0.42 && Math.abs(moved) >= 8
        let step = 0
        if (byDistance || byVelocity) {
            const dir = byDistance ? moved : (flingV !== 0 ? flingV : moved)
            step = dir > 0 ? 1 : -1
        }
        this.#setEdge(0)
        // 只是点按（没有位移）就不落 anchor，保持朗读/页码判定不被打扰。
        if (!step && Math.abs(moved) < 1) return
        // 等最后一帧的画布位置落定再吸附（WebKit 上同步读取会拿到旧值）。
        requestAnimationFrame(() => {
            if (globalThis.visualViewport.scale !== 1) return
            this.#settleDrag(state, step)
        })
    }
    #onTouchCancel() {
        this.#touchScrolled = false
        this.#scrollTouch = null
        const state = this.#touchState
        this.#touchState = null
        this.#setEdge(0)
        if (state && !state.noView && !state.blocked) this.#settleDrag(state, 0)
    }
    // 手指位移 1:1 映射到页面位移；只在章首/章尾把溢出部分压成橡皮筋。
    #dragTo(dx, dy) {
        const state = this.#touchState
        if (!state) return
        const element = this.#container
        const { scrollProp } = this
        const delta = this.#vertical ? dy : dx
        const rtl = this.#rtl
        const max = rtl ? state.origin + state.backward : state.origin + state.forward
        const min = rtl ? state.origin - state.forward : state.origin - state.backward
        const next = element[scrollProp] + delta
        let target = next
        if (next > max) target = max + (next - max) * 0.3
        else if (next < min) target = min + (next - min) * 0.3
        const slack = state.size * 0.1
        target = Math.max(min - slack, Math.min(max + slack, target))
        element[scrollProp] = target

        const advance = (target - state.origin) * (rtl ? -1 : 1)
        this.#setEdge(advance, state.size)
        // 拖到章尾/章首时提前把相邻章的解码跑起来，切章时少一段空白。
        if (advance > 0 && state.page >= state.lastPage) this.#preload(state, 1)
        else if (advance < 0 && state.page <= 1) this.#preload(state, -1)
    }
    #preload(state, dir) {
        if (!state.preloaded || state.preloaded.has(dir)) return
        if (!this.sections?.length) return
        const index = this.#adjacentIndex(dir)
        if (index == null) return
        state.preloaded.add(dir)
        // 预加载失败不影响正式切章，也不能留下未处理的 Promise rejection。
        try {
            Promise.resolve(this.sections[index].load?.()).catch(() => {})
        } catch (e) { /* ignore */ }
    }
    // 松手吸附：step=0 回弹到原位；越到章界则直接切相邻章（不滑出空白页）。
    async #settleDrag(state, step) {
        if (!this.#view || !this.sections?.length) return
        // 新章正在加载：页号还是旧章的，任何吸附都算错位，直接交给这次切章。
        if (this.#sectionLoading) return
        const { size, pages } = this
        const sign = this.#rtl ? -1 : 1
        // 切章被占用或失败时回弹到原位，避免停在拖出的偏移上「翻不动」。
        if (step > 0 && state.page >= state.lastPage
            && this.#adjacentIndex(1) != null) {
            if (await this.#turnSection(1)) return
            step = 0
        }
        if (step < 0 && state.page <= 1
            && this.#adjacentIndex(-1) != null) {
            if (await this.#turnSection(-1)) return
            step = 0
        }
        const lastPage = Math.max(1, pages - 2)
        const targetPage = Math.max(1, Math.min(lastPage, state.page + step))
        const beforeIndex = this.#index
        const beforeScroll = this.#container[this.scrollProp]
        this.#locked = true
        try {
            await this.#animateTo(sign * size * targetPage, step ? 'page' : 'snap')
        } finally {
            this.#locked = false
        }
        // 章内实在翻不动（单页章节、分栏尺寸测量异常等）但还有相邻章：
        // 直接切章，避免停在同一页上「怎么翻也翻不到下一页」。
        if (step && this.#index === beforeIndex
            && Math.abs(this.#container[this.scrollProp] - beforeScroll) < 2
            && this.#adjacentIndex(step > 0 ? 1 : -1) != null) {
            await this.#turnSection(step > 0 ? 1 : -1)
        }
        // 吸附期间被挡下的跨章方向，等这里彻底结束再补做。
        this.#flushPending()
    }
    async #turnSection(dir) {
        if (!this.#view || !this.sections?.length) return false
        if (this.#locked) {
            // 正卡在加载/动画里：本次滑动多半是「以为没反应」的补滑。
            // 切章加载期间直接忽略（旧页仍在显示，上一次翻页照样会完成）；
            // 只有被章内翻页动画挡住时才排队，保证快速连滑不丢页。
            if (!this.#sectionLoading) this.#pendingTurn = dir
            return false
        }
        this.#locked = true
        try {
            return await this.#switchSection(dir)
        } catch (e) {
            console.warn(e)
            return false
        } finally {
            this.#locked = false
            this.#flushPending()
        }
    }
    // 跨章切换统一入口：旧页一直保留到新章渲染完成（见 #display），这里只在
    // 切换成功后做一次很短的淡入。不用 View Transitions——它会把整页换成顶层
    // 快照并一直等到回调结束，加载期间所有触摸都落在快照上、手势彻底收不到，
    // 首次打开（解压/解码最慢）时就会出现「滑好几次才翻过去」。
    async #switchSection(dir) {
        this.#sectionLoading = true
        try {
            const ok = await this.#goToAdjacent(dir)
            if (ok) this.#animateSwap(dir)
            return ok
        } finally {
            this.#sectionLoading = false
        }
    }
    // 加载期间被挡下的跨章翻页：解锁后补做一次（连续快滑不会白滑）。
    // 仍有别的操作持锁时先留着，等那次操作结束时再补，避免两个切章并发。
    #flushPending() {
        const dir = this.#pendingTurn
        if (!dir || this.#locked) return
        this.#pendingTurn = 0
        Promise.resolve().then(() => this.#turnSection(dir))
    }
    // 跨章切换的进场动画：新章已排版好并换上来后，做一次很短的滑入 + 淡入。
    // 只用 WAAPI，不依赖 View Transitions（后者加载期间会挡住所有触摸）。
    #animateSwap(dir) {
        if (document.hidden) return
        const element = this.#container
        if (!element?.animate) return
        try {
            if (matchMedia('(prefers-reduced-motion: reduce)').matches) return
        } catch (e) { /* ignore */ }
        // 滚动/竖排模式不做水平位移，只淡入，避免与原生滚动抢视觉。
        const shift = this.scrolled || this.#vertical ? 0 : -dir * 12
        try {
            element.animate([
                { opacity: 0.25, transform: `translateX(${shift}%)` },
                { opacity: 1, transform: 'translateX(0)' },
            ], { duration: 180, easing: 'cubic-bezier(.22,.61,.36,1)' })
        } catch (e) { /* 老内核不支持 WAAPI 时保持硬切 */ }
    }
    // 接缝阴影：前进方向露出下一页边缘的极轻投影，位移越大越明显。
    #setEdge(delta, size = this.size) {
        const left = this.#edgeL
        const right = this.#edgeR
        if (!left || !right) return
        const opacity = size > 0
            ? Math.min(0.9, Math.abs(delta) / (size * 0.6)) : 0
        left.style.opacity = delta < 0 ? opacity : 0
        right.style.opacity = delta > 0 ? opacity : 0
    }
    // allows one to process rects as if they were LTR and horizontal
    #getRectMapper() {
        if (this.scrolled) {
            const size = this.viewSize
            const margin = this.#margin
            return this.#vertical
                ? ({ left, right }) =>
                    ({ left: size - right - margin, right: size - left - margin })
                : ({ top, bottom }) => ({ left: top + margin, right: bottom + margin })
        }
        const pxSize = this.pages * this.size
        return this.#rtl
            ? ({ left, right }) =>
                ({ left: pxSize - right, right: pxSize - left })
            : this.#vertical
                ? ({ top, bottom }) => ({ left: top, right: bottom })
                : f => f
    }
    async #scrollToRect(rect, reason) {
        if (this.scrolled) {
            const offset = this.#getRectMapper()(rect).left - this.#margin
            return this.#scrollTo(offset, reason)
        }
        const offset = this.#getRectMapper()(rect).left
        return this.#scrollToPage(Math.floor(offset / this.size) + (this.#rtl ? -1 : 1), reason)
    }
    async #scrollTo(offset, reason, smooth) {
        const element = this.#container
        const { scrollProp, size } = this
        if (element[scrollProp] === offset) {
            this.#scrollBounds = [offset, this.atStart ? 0 : size, this.atEnd ? 0 : size]
            this.#afterScroll(reason)
            return
        }
        // FIXME: vertical-rl only, not -lr
        if (this.scrolled && this.#vertical) offset = -offset
        // 翻页（按钮 / 松手吸附 / 章内平滑滚动）统一带动画，时长按距离在
        // 250–350ms 内浮动：短回弹不拖，整页翻转给足过程。
        // 注意：不能在自定义元素构造函数里 setAttribute('animated')，
        // 那样 createElement 会抛「The result must not have attributes」，这里直接内部生效。
        if (reason === 'snap' || smooth) {
            return this.#animateTo(offset, reason)
        }
        else {
            element[scrollProp] = offset
            this.#scrollBounds = [offset, this.atStart ? 0 : size, this.atEnd ? 0 : size]
            this.#afterScroll(reason)
        }
    }
    // 可被新手势接管的滚动动画：token 变了就停止写 scroll、也不落 anchor，
    // 由接管方从当前位置继续，避免 rAF 与手指抢同一个 scrollLeft。
    #animateTo(offset, reason) {
        const element = this.#container
        const { scrollProp, size } = this
        const from = element[scrollProp]
        const distance = Math.abs(offset - from)
        const duration = Math.min(350, Math.max(250, 250 + (distance / size) * 80))
        const token = ++this.#animToken
        return new Promise(resolve => {
            let start
            const step = now => {
                if (token !== this.#animToken) return resolve(false)
                if (document.hidden) {
                    element[scrollProp] = offset
                    return resolve(true)
                }
                start ??= now
                const fraction = Math.min(1, (now - start) / duration)
                element[scrollProp] = from + (offset - from) * easeOutCubic(fraction)
                if (fraction < 1) requestAnimationFrame(step)
                else resolve(true)
            }
            if (document.hidden) {
                element[scrollProp] = offset
                return resolve(true)
            }
            requestAnimationFrame(step)
        }).then(done => {
            if (!done) return
            element[scrollProp] = offset
            this.#scrollBounds = [offset, this.atStart ? 0 : size, this.atEnd ? 0 : size]
            this.#afterScroll(reason)
        })
    }
    async #scrollToPage(page, reason, smooth) {
        const offset = this.size * (this.#rtl ? -page : page)
        return this.#scrollTo(offset, reason, smooth)
    }
    async scrollToAnchor(anchor, select) {
        return this.#scrollToAnchor(anchor, select ? 'selection' : 'navigation')
    }
    async #scrollToAnchor(anchor, reason = 'anchor') {
        this.#anchor = anchor
        const rects = uncollapse(anchor)?.getClientRects?.()
        // if anchor is an element or a range
        if (rects) {
            // when the start of the range is immediately after a hyphen in the
            // previous column, there is an extra zero width rect in that column
            const rect = Array.from(rects)
                .find(r => r.width > 0 && r.height > 0) || rects[0]
            if (!rect) return
            await this.#scrollToRect(rect, reason)
            return
        }
        // if anchor is a fraction
        if (this.scrolled) {
            await this.#scrollTo(anchor * this.viewSize, reason)
            return
        }
        const { pages } = this
        if (!pages) return
        const textPages = pages - 2
        const newPage = Math.round(anchor * (textPages - 1))
        await this.#scrollToPage(newPage + 1, reason)
    }
    #getVisibleRange() {
        if (this.scrolled) return getVisibleRange(this.#view.document,
            this.start + this.#margin, this.end - this.#margin, this.#getRectMapper())
        const size = this.#rtl ? -this.size : this.size
        return getVisibleRange(this.#view.document,
            this.start - size, this.end - size, this.#getRectMapper())
    }
    #afterScroll(reason) {
        const range = this.#getVisibleRange()
        this.#lastVisibleRange = range
        // don't set new anchor if relocation was to scroll to anchor
        if (reason !== 'selection' && reason !== 'navigation' && reason !== 'anchor')
            this.#anchor = range
        else this.#justAnchored = true

        const index = this.#index
        const detail = { reason, range, index }
        if (this.scrolled) detail.fraction = this.start / this.viewSize
        else if (this.pages > 0) {
            const { page, pages } = this
            this.#header.style.visibility = page > 1 ? 'visible' : 'hidden'
            detail.fraction = (page - 1) / (pages - 2)
            detail.size = 1 / (pages - 2)
        }
        this.dispatchEvent(new CustomEvent('relocate', { detail }))
    }
    async #display(promise) {
        const { index, src, anchor, onLoad, select } = await promise
        this.#index = index
        const hasFocus = this.#view?.document?.hasFocus()
        if (src) {
            const { view, old } = this.#createView()
            const afterLoad = doc => {
                if (doc.head) {
                    const $styleBefore = doc.createElement('style')
                    doc.head.prepend($styleBefore)
                    const $style = doc.createElement('style')
                    doc.head.append($style)
                    this.#styleMap.set(doc, [$styleBefore, $style])
                }
                onLoad?.({ doc, index })
            }
            const beforeRender = this.#beforeRender.bind(this)
            try {
                await view.load(src, afterLoad, beforeRender)
            } catch (e) {
                // 新章装载失败：撤掉这一帧回到旧页，绝不能留下两个帧或空白页。
                try { view.destroy() } catch (x) { /* ignore */ }
                try { this.#container.removeChild(view.element) } catch (x) { /* ignore */ }
                if (this.#view === view) this.#view = old ?? null
                throw e
            }
            // 新章已排版完成，这时才摘掉旧帧：切换过程中始终有一页可见。
            if (old && old !== view) {
                try { old.destroy() } catch (e) { /* ignore */ }
                try { this.#container.removeChild(old.element) } catch (e) { /* ignore */ }
            }
            this.dispatchEvent(new CustomEvent('create-overlayer', {
                detail: {
                    doc: view.document, index,
                    attach: overlayer => view.overlayer = overlayer,
                },
            }))
        }
        await this.scrollToAnchor((typeof anchor === 'function'
            ? anchor(this.#view.document) : anchor) ?? 0, select)
        if (hasFocus) this.focusView()
    }
    #canGoToIndex(index) {
        return index >= 0 && index <= this.sections.length - 1
    }
    async #goTo({ index, anchor, select}) {
        // 目标章节无效时直接放弃：切章失败不能把 #index 写坏，
        // 否则后续 #adjacentIndex 全部返回 null，整本书都翻不动。
        if (index == null || !this.#canGoToIndex(index) || !this.sections[index]) return false
        if (index === this.#index) {
            await this.#display({ index, anchor, select })
            return true
        }
        const oldIndex = this.#index
        const onLoad = detail => {
            this.sections[oldIndex]?.unload?.()
            this.setStyles(this.#styles)
            this.dispatchEvent(new CustomEvent('load', { detail }))
        }
        const loaded = await Promise.resolve()
            .then(() => this.sections[index].load())
            .then(src => ({ index, src, anchor, onLoad, select }))
            .catch(e => {
                console.warn(e)
                console.warn(new Error(`Failed to load section ${index}`))
                return null
            })
        // 加载失败保持当前章节与页位置，允许稍后重试，不再 #display({})。
        if (!loaded?.src) return false
        await this.#display(loaded)
        return true
    }
    async goTo(target) {
        if (this.#locked) return
        const resolved = await target
        if (this.#canGoToIndex(resolved.index)) {
            const ok = await this.#goTo(resolved)
            // 目录/书签显式跳转成功即解除「损坏」标记，允许后续再试。
            if (ok) this.#broken.delete(resolved.index)
            return ok
        }
    }
    #scrollPrev(distance) {
        if (!this.#view) return true
        if (this.scrolled) {
            if (this.start > 0) return this.#scrollTo(
                Math.max(0, this.start - (distance ?? this.size)), null, true)
            return true
        }
        // 章首：直接切上一章，不先滑出一张空白页（避免闪白）。
        if (this.page <= 1 && this.#adjacentIndex(-1) != null) return true
        if (this.atStart) return
        const page = this.page - 1
        return this.#scrollToPage(page, 'page', true)
            // false = 动画被新手势接管，交给手势决定，不在这里切章。
            .then(settled => settled === false ? false : page <= 0)
    }
    #scrollNext(distance) {
        if (!this.#view) return true
        if (this.scrolled) {
            if (this.viewSize - this.end > 2) return this.#scrollTo(
                Math.min(this.viewSize, distance ? this.start + distance : this.end), null, true)
            return true
        }
        // 章尾：直接切下一章，不先滑出一张空白页（避免闪白）。
        if (this.page >= this.pages - 2 && this.#adjacentIndex(1) != null) return true
        if (this.atEnd) return
        const page = this.page + 1
        const pages = this.pages
        return this.#scrollToPage(page, 'page', true)
            // false = 动画被新手势接管，交给手势决定，不在这里切章。
            .then(settled => settled === false ? false : page >= pages - 1)
    }
    get atStart() {
        return this.#adjacentIndex(-1) == null && this.page <= 1
    }
    get atEnd() {
        return this.#adjacentIndex(1) == null && this.page >= this.pages - 2
    }
    #adjacentIndex(dir) {
        if (!Number.isInteger(this.#index)) return null
        for (let index = this.#index + dir; this.#canGoToIndex(index); index += dir)
            // spine 里可能有解析失败的空项，跳过以免切章时 load() 抛异常。
            if (this.sections[index] && this.sections[index].linear !== 'no'
                && !this.#isBroken(index)) return index
        return null
    }
    // 坏章只冷却一段时间：解压/解析失败常常是临时的（内存紧张、blob 未就绪），
    // 过期后允许重试，避免一章坏掉就把前后整段都锁死到重启阅读页。
    #isBroken(index) {
        const at = this.#broken.get(index)
        if (at == null) return false
        if (Date.now() - at > 20000) {
            this.#broken.delete(index)
            return false
        }
        return true
    }
    // 依次尝试相邻章：spine 指向的文件缺失/损坏时 load() 会失败，只试一个会
    // 让整本书卡在当页（例如封面后的扉页坏掉，首页就永远翻不过去）。
    // 失败即跳过该章继续找，全部失败才返回 false 由调用方回弹。
    async #goToAdjacent(dir) {
        if (!Number.isInteger(this.#index)) return false
        for (let index = this.#index + dir; this.#canGoToIndex(index); index += dir) {
            if (!this.sections[index] || this.sections[index].linear === 'no'
                || this.#isBroken(index)) continue
            let ok = false
            try {
                ok = await this.#goTo({
                    index,
                    anchor: dir < 0 ? () => 1 : () => 0,
                })
            } catch (e) {
                console.warn(e)
            }
            if (ok) {
                this.#broken.delete(index)
                return true
            }
            this.#broken.set(index, Date.now())
        }
        return false
    }
    async #turnPage(dir, distance) {
        if (this.#locked) {
            // 切章加载期间不排队：旧页还在显示，这次多半是对上一次的重复操作。
            if (!this.#sectionLoading) this.#pendingTurn = dir
            return
        }
        this.#locked = true
        try {
            const prev = dir === -1
            const beforeIndex = this.#index
            const beforePage = this.page
            const beforeScroll = this.#container[this.scrollProp]
            const shouldGo = await (prev
                ? this.#scrollPrev(distance) : this.#scrollNext(distance))
            if (shouldGo) {
                // 相邻章可能损坏：交给 #goToAdjacent 逐个跳过。
                await this.#switchSection(dir)
            } else if (!this.scrolled && !this.#touchState
                && !(this.pages > 1)
                && this.#adjacentIndex(dir) != null
                && this.#index === beforeIndex
                && this.page === beforePage
                && Math.abs(this.#container[this.scrollProp] - beforeScroll) < 2) {
                // 尺寸/分页数测量异常导致章内无法推进：有相邻章就切过去。
                await this.#switchSection(dir)
            }
            if (shouldGo || !this.hasAttribute('animated')) await wait(100)
        } finally {
            // 跨章加载异常也必须解锁，否则整本书再也翻不动。
            this.#locked = false
            this.#flushPending()
        }
    }
    prev(distance) {
        return this.#turnPage(-1, distance)
    }
    next(distance) {
        return this.#turnPage(1, distance)
    }
    prevSection() {
        return this.goTo({ index: this.#adjacentIndex(-1) })
    }
    nextSection() {
        return this.goTo({ index: this.#adjacentIndex(1) })
    }
    firstSection() {
        const index = this.sections.findIndex(section => section.linear !== 'no')
        return this.goTo({ index })
    }
    lastSection() {
        const index = this.sections.findLastIndex(section => section.linear !== 'no')
        return this.goTo({ index })
    }
    getContents() {
        if (this.#view) return [{
            index: this.#index,
            overlayer: this.#view.overlayer,
            doc: this.#view.document,
        }]
        return []
    }
    setStyles(styles) {
        this.#styles = styles
        const $$styles = this.#styleMap.get(this.#view?.document)
        if (!$$styles) return
        const [$beforeStyle, $style] = $$styles
        if (Array.isArray(styles)) {
            const [beforeStyle, style] = styles
            $beforeStyle.textContent = beforeStyle
            $style.textContent = style
        } else $style.textContent = styles

        // NOTE: needs `requestAnimationFrame` in Chromium
        requestAnimationFrame(() =>
            this.#background.style.background = getBackground(this.#view.document))

        // needed because the resize observer doesn't work in Firefox
        this.#view?.document?.fonts?.ready?.then(() => this.#view.expand())
    }
    focusView() {
        this.#view.document.defaultView.focus()
    }
    destroy() {
        this.#observer.unobserve(this)
        this.#view.destroy()
        this.#view = null
        this.sections[this.#index]?.unload?.()
        this.#mediaQuery.removeEventListener('change', this.#mediaQueryListener)
    }
}

customElements.define('foliate-paginator', Paginator)
