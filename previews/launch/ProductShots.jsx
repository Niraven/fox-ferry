import React from 'react';
import {AbsoluteFill, Easing, interpolate, useCurrentFrame} from 'remotion';

const ink = '#111a20';
const paper = '#f3eee2';
const muted = '#aab7bb';
const accent = '#f36d4e';
const line = '#414a4c';
const ease = Easing.bezier(0.22, 1, 0.36, 1);
const clamp = {extrapolateLeft: 'clamp', extrapolateRight: 'clamp'};

function ramp(frame, start, end, easing = ease) {
  return interpolate(frame, [start, end], [0, 1], {...clamp, easing});
}

function place(left, top) {
  return {position: 'absolute', left, top};
}

const title = {fontWeight: 570, letterSpacing: '-0.045em', lineHeight: 1.05};
const mono = {fontFamily: "'SFMono-Regular', 'DejaVu Sans Mono', monospace"};

function ButtonFace({children, primary, press = 0}) {
  return <div style={{
    display: 'inline-flex', alignItems: 'center', justifyContent: 'center',
    height: 43, padding: '0 16px', borderRadius: 9,
    background: primary ? accent : '#303c42', border: primary ? '1px solid transparent' : '1px solid #475359',
    color: primary ? ink : paper, fontSize: 20, fontWeight: 620, whiteSpace: 'nowrap',
    transform: `scale(${1 - press * 0.045})`,
  }}>{children}</div>;
}

function PaperFile() {
  return <div style={{position: 'relative', width: 43, height: 53, flexShrink: 0}}>
    <div style={{position: 'absolute', inset: 0, background: paper, borderRadius: 3,
      clipPath: 'polygon(0 0, 68% 0, 100% 26%, 100% 100%, 0 100%)'}}/>
    <div style={{...place(29, 0), width: 14, height: 14, background: '#bbb9ae',
      clipPath: 'polygon(0 0, 100% 100%, 0 100%)'}}/>
    <div style={{...place(6, 31), ...mono, fontSize: 12, letterSpacing: '0.04em', fontWeight: 700, color: '#9e412e'}}>PDF</div>
  </div>;
}

function Pointer({x, y, opacity, press}) {
  const polygon = 'polygon(0 0, 0 90%, 21% 69%, 35% 100%, 52% 92%, 39% 62%, 72% 59%)';
  return <div style={{...place(x, y), width: 28, height: 34, opacity, transformOrigin: '0 0',
    transform: `rotate(-8deg) scale(${1 - press * 0.12})`}}>
    <div style={{position: 'absolute', inset: 0, background: ink, clipPath: polygon}}/>
    <div style={{position: 'absolute', inset: '3px 3px 4px 2px', background: paper, clipPath: polygon}}/>
  </div>;
}

function Envelope({opacity, progress}) {
  return <div style={{position: 'absolute', left: '50%', top: '50%', width: 264, height: 166,
    transform: `translate(-50%, -50%) scale(${0.86 + progress * 0.14})`,
    opacity, overflow: 'hidden', borderRadius: 3, backgroundColor: '#d5c7ae'}}>
    <div style={{position: 'absolute', inset: 0, background: '#e8dac0',
      clipPath: 'polygon(0 0, 50% 55%, 0 100%)'}}/>
    <div style={{position: 'absolute', inset: 0, background: '#dfcfb3',
      clipPath: 'polygon(100% 0, 100% 100%, 50% 55%)'}}/>
    <div style={{position: 'absolute', inset: 0, background: '#ece0c8',
      clipPath: 'polygon(0 100%, 48% 43%, 52% 43%, 100% 100%)'}}/>
    <div style={{position: 'absolute', inset: 0, background: '#c6b79f',
      clipPath: 'polygon(0 0, 100% 0, 52% 60%, 48% 60%)'}}/>
    <div style={{position: 'absolute', inset: 0, background: paper,
      clipPath: 'polygon(0 0, 100% 0, 52% 57%, 48% 57%)'}}/>
    <div style={{position:'absolute',left:'45%',top:'50%',width:'10%',height:'13%',
      borderRadius:'47% 53% 46% 54%',background:'#a42d21',boxShadow:'inset 0 0 0 2px #b84938,0 2px 3px #7a6958'}}/>
  </div>;
}

function SendShot({frame, width, height, portrait}) {
  const dismiss = ramp(frame, 80, 96);
  const chooser = ramp(frame, 32, 47);
  const pressFile = ramp(frame, 28, 30) - ramp(frame, 31, 36);
  const pressSend = ramp(frame, 76, 78) - ramp(frame, 79, 84);
  const divider = portrait ? 171 : 145;
  const sendX = width - 104;
  const sendY = divider + 97;
  const flyIn = ramp(frame, 3, 28);
  const choose = ramp(frame, 46, 74);
  const x = interpolate(flyIn, [0, 1], [width * 0.81, 98]) + choose * (sendX + 34 - 98);
  const y = interpolate(flyIn, [0, 1], [height - 23, divider + 32]) + choose * (sendY + 20 - divider - 32);

  return <>
    <div style={{position: 'absolute', inset: 0, opacity: 1 - dismiss, transform: `translateY(${-8 * dismiss}px)`}}>
      <div style={{...place(0, 3), fontSize: 24, color: muted}}>Send to</div>
      <div style={{...place(-2, 39), ...title, fontSize: portrait ? 55 : 68}}>studio-linux</div>
      <div style={{...place(0, divider - 14), width: '100%', borderTop: `1px solid ${line}`}}/>
      <div style={{...place(0, divider + 8), display: 'flex', gap: 9, opacity: 1 - chooser}}>
        <ButtonFace press={pressFile}>Send file…</ButtonFace>
        <ButtonFace>Send link…</ButtonFace>
      </div>
      <div style={{...place(0, divider), width: '100%', opacity: chooser, transform: `translateY(${8 * (1 - chooser)}px)`}}>
        <div style={{display: 'flex', alignItems: 'center', gap: 16, padding: '12px 14px',
          borderRadius: 8, background: '#2b383e', border: '1px solid #526268'}}>
          <PaperFile/><span style={{fontSize: portrait ? 29 : 32, fontWeight: 560, letterSpacing: '-0.025em'}}>field-notes.pdf</span>
        </div>
      </div>
      <div style={{...place(sendX, sendY), opacity: chooser}}><ButtonFace primary press={pressSend}>Send</ButtonFace></div>
      <Pointer x={x} y={y} opacity={ramp(frame, 2, 10) * (1 - dismiss)} press={Math.max(pressFile, pressSend)}/>
    </div>
    <Envelope progress={ramp(frame, 83, 109)} opacity={ramp(frame, 84, 101)}/>
  </>;
}

function ReceiptShot({frame, width, portrait}) {
  const reveal = ramp(frame, 18, 36);
  const path = portrait ? '…/field-notes.pdf' : '…/Downloads/…/field-notes.pdf';
  return <div style={{position: 'absolute', inset: 0}}>
    <div style={{...place(0, 0), display: 'flex', alignItems: 'center', gap: 15}}>
      <PaperFile/><div style={{...title, fontSize: portrait ? 34 : 41}}>field-notes.pdf</div>
    </div>
    <div style={{...place(0, 80), width: '100%', borderTop: `1px solid ${line}`}}/>
    <div style={{...place(0, 106), fontSize: 23, color: muted, opacity: 1 - reveal}}>Transferring…</div>
    <div style={{...place(0, 100), width, opacity: reveal, transform: `translateY(${8 * (1 - reveal)}px)`}}>
      <div style={{display: 'flex', alignItems: 'center', gap: 10, color: paper, fontSize: 24}}>
        <span style={{position: 'relative', width: 23, height: 23, boxSizing: 'border-box', borderRadius: '50%', border: `2px solid ${accent}`}}>
          <span style={{...place(4, 5), width: 9, height: 5, borderLeft: `2px solid ${accent}`, borderBottom: `2px solid ${accent}`, transform: 'rotate(-45deg)'}}/>
        </span>
        Delivered to
      </div>
      <div style={{...title, fontSize: portrait ? 55 : 68, marginTop: 8}}>studio-linux</div>
      <div style={{display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, marginTop: 22}}>
        <span style={{...mono, color: muted, fontSize: portrait ? 16 : 17}}>{path}</span>
        <ButtonFace>Show</ButtonFace>
      </div>
    </div>
  </div>;
}

export function ProductShot({mode, portrait = false}) {
  const frame = useCurrentFrame();
  const width = portrait ? 360 : 574;
  const height = portrait ? 355 : 308;
  const scale = portrait ? 1.66 : 1.67;
  return <AbsoluteFill style={{backgroundColor: ink, color: paper, fontFamily: 'Inter, -apple-system, "DejaVu Sans", sans-serif',
    overflow: 'hidden', WebkitFontSmoothing: 'antialiased'}}>
    <div style={{width, height, position: 'absolute', left: '50%', top: '50%',
      transform: `translate(-50%, -50%) scale(${scale})`, transformOrigin: 'center'}}>
      {mode === 'send'
        ? <SendShot frame={frame} width={width} height={height} portrait={portrait}/>
        : <ReceiptShot frame={frame} width={width} portrait={portrait}/>}
    </div>
  </AbsoluteFill>;
}
