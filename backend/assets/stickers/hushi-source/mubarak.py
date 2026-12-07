"""Hushi Greetings — free greeting stickers (Jummah, Ramadan, Eid, everyday Islamic phrases).

Uses the same Hushi character as generate.py. Render:
  python3 mubarak.py /tmp/mubarak-svg
  for f in /tmp/mubarak-svg/*.svg; do rsvg-convert -w 512 -h 512 "$f" -o "${f%.svg}.png"; done
then convert the PNGs to WebP into backend/assets/stickers/hushi-mubarak/ (see the bottom of this file).
"""
import os
import sys

# reuse the character parts (body, eyes, mouth, hands, text_tag, heart) from generate.py
_src = open(os.path.join(os.path.dirname(__file__), 'generate.py')).read().split('P = {}')[0]
_ns = {'__name__': 'hushi_parts', 'sys': sys}
sys_argv = sys.argv
sys.argv = [sys.argv[0], '/tmp/unused']
exec(_src, _ns)  # noqa: S102 — our own file
sys.argv = sys_argv
body, eyes, mouth, hands, cheeks, text_tag, heart = (_ns[k] for k in ('body', 'eyes', 'mouth', 'hands', 'cheeks', 'text_tag', 'heart'))
VIO1, VIO2 = _ns['VIO1'], _ns['VIO2']

GREEN = ('#3FD8A0', '#0E8A6A')
NIGHT = ('#6C5FD6', '#2E2470')

def crescent(x, y, s=1.0):
    return (f'<g transform="translate({x} {y}) scale({s})"><path d="M0 -54 A54 54 0 1 0 50 26 A42 42 0 1 1 0 -54Z" '
            'fill="url(#gold)" stroke="#fff" stroke-width="6"/></g>')

def star(x, y, r=1.0, fill='#FFE08A'):
    return (f'<path transform="translate({x} {y}) scale({r})" d="M0 -16 l5 11 l12 1 l-9 8 l3 12 l-11 -6 l-11 6 l3 -12 l-9 -8 l12 -1z" '
            f'fill="{fill}" stroke="#fff" stroke-width="3"/>')

def mosque(x, y, s=1.0):
    # a simple dome with a minaret, gold on white outline
    return (f'<g transform="translate({x} {y}) scale({s})" stroke="#fff" stroke-width="6" stroke-linejoin="round">'
            '<path d="M-50 40 V0 Q-50 -46 0 -60 Q50 -46 50 0 V40 Z" fill="url(#gold)"/>'
            '<rect x="62" y="-50" width="22" height="90" rx="6" fill="url(#gold)"/>'
            '<path d="M73 -74 L84 -50 H62 Z" fill="url(#gold)"/>'
            '<path d="M0 -62 V-84" stroke="#F2A91F" stroke-width="6"/><circle cx="0" cy="-90" r="7" fill="#FFE08A"/>'
            '<path d="M-14 40 V12 Q0 -4 14 12 V40" fill="#0E8A6A" stroke="none"/></g>')

def lantern(x, y, s=1.0):
    return (f'<g transform="translate({x} {y}) scale({s})" stroke="#fff" stroke-width="5" stroke-linejoin="round">'
            '<path d="M0 -70 V-52" stroke="#F2A91F" stroke-width="5"/><circle cx="0" cy="-74" r="7" fill="url(#gold)"/>'
            '<path d="M-22 -52 H22 L30 -36 H-30 Z" fill="url(#gold)"/>'
            '<path d="M-30 -36 Q-40 10 -22 44 H22 Q40 10 30 -36 Z" fill="#FFB547"/>'
            '<path d="M-14 -24 Q-20 10 -10 34 H10 Q20 10 14 -24 Z" fill="#FFF3C4" stroke="none"/>'
            '<path d="M-24 44 H24 L16 58 H-16 Z" fill="url(#gold)"/></g>')

def raised_hands():
    # both hands up, as in dua
    return ('<g transform="rotate(-18 96 200)"><ellipse cx="96" cy="200" rx="28" ry="40" fill="#6E52F2"/></g>'
            '<g transform="rotate(18 416 200)"><ellipse cx="416" cy="200" rx="28" ry="40" fill="#6E52F2"/></g>')

def dates_plate(x, y):
    return (f'<g transform="translate({x} {y})" stroke="#fff" stroke-width="5">'
            '<ellipse cx="0" cy="20" rx="78" ry="20" fill="#E9E4FF"/>'
            '<ellipse cx="-30" cy="4" rx="22" ry="14" fill="#7A3E1D"/><ellipse cx="2" cy="-6" rx="22" ry="14" fill="#8B4A22"/>'
            '<ellipse cx="32" cy="6" rx="22" ry="14" fill="#7A3E1D"/></g>')

def tinted(colors):
    return body().replace(VIO1, colors[0]).replace(VIO2, colors[1])

P = {}
P['jummah'] = ('🕌🤲😊', tinted(GREEN) + eyes('happy') + cheeks() + mouth('smile') + hands('down')
               + mosque(400, 110, 0.9) + star(96, 70, 1.4)
               + text_tag('Jummah Mubarak', y=486, size=40, bg='#0E8A6A', w=400))
P['ramadan'] = ('🌙🏮✨', tinted(NIGHT) + eyes('happy') + cheeks() + mouth('smile') + hands('down')
                + crescent(100, 86, 1.0) + lantern(420, 120, 1.0) + star(170, 40, 0.9) + star(60, 170, 0.7)
                + text_tag('Ramadan Kareem', y=486, size=40, bg='#2E2470', w=400))
P['eid'] = ('🌙🎉🤗', tinted(GREEN) + eyes('happy') + cheeks() + mouth('open') + hands('wave')
            + crescent(92, 80, 1.0) + star(160, 60, 1.0)
            + text_tag('Eid Mubarak', y=486, size=44, bg='#0E8A6A', w=330))
P['salam'] = ('🤝😊🙏', body() + eyes('happy') + cheeks() + mouth('smile') + hands('wave')
              + text_tag('Assalamu Alaikum', y=486, size=36, bg='#12B89C', w=420))
P['iftar'] = ('🍽️🌇😋', tinted(('#FFB06B', '#E0662E')) + eyes('happy') + cheeks() + mouth('open') + hands('down')
              + dates_plate(256, 420) + '<circle cx="420" cy="80" r="40" fill="url(#gold)" stroke="#fff" stroke-width="6"/>'
              + text_tag('Iftar time!', y=58, size=52, bg='#E0662E', w=330))
P['mashallah'] = ('😍✨🤩', body() + eyes('stars') + cheeks() + mouth('open') + hands('cheeks')
                  + star(436, 110, 1.6) + star(80, 120, 1.1)
                  + text_tag('MashaAllah', y=58, size=54, bg='#F2A91F', w=360))
P['inshallah'] = ('🤞🙂🤲', body() + eyes('look_up') + cheeks() + mouth('small') + hands('chin')
                  + text_tag('InshaAllah', y=58, size=54, bg='#6D4AFF', w=350))
P['alhamdulillah'] = ('🙏😌💚', tinted(GREEN) + eyes('closed') + cheeks() + mouth('smile')
                      + '<ellipse cx="256" cy="372" rx="40" ry="28" fill="#0B6E55"/>'
                      + text_tag('Alhamdulillah', y=58, size=48, bg='#0E8A6A', w=390))
P['jazakallah'] = ('🙏💜😊', body() + eyes('happy') + cheeks() + mouth('smile')
                   + '<ellipse cx="256" cy="372" rx="40" ry="28" fill="#6E52F2"/>' + heart(434, 96, 1.2)
                   + text_tag('JazakAllah Khair', y=486, size=38, bg='#6D4AFF', w=400))
P['ameen'] = ('🤲🙏✨', tinted(NIGHT) + eyes('closed') + cheeks() + mouth('small') + raised_hands()
              + star(256, 60, 1.3) + star(150, 90, 0.8) + star(362, 90, 0.8)
              + text_tag('Ameen', y=486, size=52, bg='#2E2470', w=260))

if __name__ == '__main__':
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for k, (emoji, inner) in P.items():
        open(f'{out}/{k}.svg', 'w').write(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="-10 -40 532 560" width="512" height="512">{inner}</svg>')
    open(f'{out}/emoji.txt', 'w').write('\n'.join(f'{k}\t{e}' for k, (e, _) in P.items()))
    print(len(P))
