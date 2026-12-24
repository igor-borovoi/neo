#compdef neo-zig
# zsh completion for neo-zig
# Place in a directory on your $fpath, e.g. /usr/local/share/zsh/site-functions/

_neo-zig() {
    local -a colors charsets colormodes details

    colors=(
        'green:classic Matrix green'
        'green2:alternate green'
        'green3:alternate green'
        'gold:gold / amber'
        'red:red'
        'blue:blue'
        'cyan:cyan'
        'yellow:yellow'
        'orange:orange'
        'purple:purple'
        'pink:pink'
        'pink2:alternate pink'
        'rainbow:cycling rainbow'
        'gray:grayscale'
        'vaporwave:vaporwave palette'
        'custom:your colors, from the settings file'
    )

    charsets=(
        'mix:80% katakana / 10% cyrillic / 6% braille / 4% ASCII (default)'
        'katakana:Japanese katakana'
        'ascii:ASCII printable characters'
        'extended:extended ASCII'
        'english:English letters only'
        'digits:decimal digits 0-9'
        'punc:punctuation'
        'binary:binary 0s and 1s'
        'hex:hexadecimal'
        'cyrillic:Cyrillic script'
        'greek:Greek alphabet'
        'arabic:Arabic script (flows left-to-right)'
        'hebrew:Hebrew script'
        'devanagari:Devanagari script'
        'braille:Braille patterns'
        'runic:Runic alphabet'
    )

    colormodes=(
        'mono:monochrome (no color)'
        '16:16-color mode'
        '256:256-color mode'
        '32:truecolor mode'
    )

    details=(
        'auto:lower it while the terminal cannot keep up, after the frame rate (default)'
        'full:the whole gradient, with bold'
        'plain:brighter instead of bold'
        'medium:brighter instead of bold, half of the gradient steps'
        'low:brighter instead of bold, a quarter of the gradient steps'
        'flat:no bold, one color and the head'
    )

    _arguments -s \
        '(-h --help)'{-h,--help}'[show help message]' \
        '(-V --version)'{-V,--version}'[print version]' \
        '(-S --speed)'{-S,--speed}'=[set scroll speed, 1-100 (default: 20)]:speed' \
        '(-c --color)'{-c,--color}'=[set color]:color:->color' \
        '--colormode=[set color mode]:mode:->colormode' \
        '(-m --message)'{-m,--message}'=[reveal a message in the rain]:message text' \
        '(-a --async)'{-a,--async}'[asynchronous scroll speed]' \
        '--charset=[character set]:charset:->charset' \
        '--no-glitch[disable glitch animation]' \
        '--detail=[shading detail]:level:->detail' \
        '--fps=[frame rate, auto or 5-240]:rate:(auto 120 60 30 20)' \
        '--density=[how much rain falls, 0.1-1.0]:share (number)' \
        '--seed=[random seed for reproducible output]:seed (integer)' \
        '--droplets=[maximum number of droplets]:count (integer)' \
        '--benchmark=[run benchmark for N seconds]:seconds'

    case $state in
        color)
            _describe 'color' colors ;;
        colormode)
            _describe 'color mode' colormodes ;;
        detail)
            _describe 'detail level' details ;;
        charset)
            _describe 'charset' charsets ;;
    esac
}

_neo-zig "$@"
