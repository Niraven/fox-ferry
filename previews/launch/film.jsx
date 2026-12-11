import React from "react";
import {
  AbsoluteFill, Audio, Composition, Easing, Img, OffthreadVideo,
  Sequence, interpolate, registerRoot, staticFile, useCurrentFrame,
} from "remotion";
import {ProductShot} from "./ProductShots";

const cream = "#fff3dd";
const ink = "#111a20";
const bounded = {extrapolateLeft: "clamp", extrapolateRight: "clamp"};
const rise = (frame, start, end) => interpolate(frame, [start, end], [0, 1], {
  ...bounded, easing: Easing.bezier(.16, 1, .3, 1),
});

function TitleOverHarbor({portrait, opening = false}) {
  const frame = useCurrentFrame();
  const reveal = rise(frame, 0, opening ? 11 : 24);
  const detail = rise(frame, 12, 32);
  const imageStyle = portrait
    ? {width: "100%", height: opening ? "100%" : "76%", objectPosition: "66% center"}
    : {width: "100%", height: "100%", objectPosition: "center"};
  const headingSize = portrait ? 138 : 161;
  const words = opening ? ["From", "Mac."] : ["Fox", "Ferry"];
  return <AbsoluteFill style={{backgroundColor: ink, overflow: "hidden"}}>
    <Img src={staticFile("crossing.jpg")} style={{
      ...imageStyle, objectFit: "cover", transformOrigin: "67% 43%",
      transform: `scale(${(opening ? 1.14 : 1.04) + frame * (opening ? .0015 : .00045)})`,
    }}/>
    <AbsoluteFill style={{background: portrait
      ? "linear-gradient(to top,#10191e 2%,rgba(16,25,30,.92) 24%,transparent 60%)"
      : "linear-gradient(90deg,rgba(7,16,23,.85),rgba(7,16,23,.39) 36%,transparent 64%)"}}/>
    <div style={{position:"absolute", left:portrait?48:65, bottom:portrait?103:63, color:cream}}>
      <div style={{fontFamily:"Instrument,serif",fontStyle:"italic",fontSize:headingSize,
          letterSpacing:"-.055em",lineHeight:1.1, paddingRight:18}}>
        {words.map((word,i)=><span key={word} style={{display:"inline-block",marginRight:'.14em',
          transform:`translateY(${(1-rise(frame, i*2, (opening?10:21)+i*2))*headingSize*.38}px)`,
          opacity:opening ? .8+.2*reveal : reveal}}>{word}</span>)}
      </div>
      {!opening && <div style={{fontFamily:"Inter,sans-serif",fontSize:portrait?31:28,
        lineHeight:1.35, fontWeight:500, letterSpacing:"-.025em", marginTop:4,
        opacity: detail, transform:`translateY(${9*(1-detail)}px)`}}>
        Your Linux workspace on your Mac.
      </div>}
    </div>
  </AbsoluteFill>;
}

function Crossing({portrait}) {
  const f=useCurrentFrame();
  return <AbsoluteFill style={{overflow:"hidden"}}>
    <OffthreadVideo muted src={staticFile("crossing.mp4")} style={{
      width:"100%",height:"100%",objectFit:"cover",objectPosition:portrait?"65% center":"50% center",
    }}/>
    <div style={{position:"absolute",bottom:portrait?111:58,left:portrait?48:65,
        color:cream,fontFamily:"Instrument,serif",fontStyle:"italic", fontSize:portrait?118:121,
        letterSpacing:"-.055em",lineHeight:1.1,textShadow:"0 2px 20px rgba(10,20,26,.47)",
        opacity:rise(f,4,18), transform:`translateY(${(1-rise(f,4,18))*28}px)`}}>
      To Linux.
    </div>
  </AbsoluteFill>;
}

function Arrival({portrait}) {
  const f=useCurrentFrame();
  return <AbsoluteFill style={{overflow:"hidden"}}>
    <Img src={staticFile("arrival.jpg")} style={{width:"100%",height:"100%",objectFit:"cover",
      objectPosition:portrait?"53% center":"50% center",transformOrigin:"56% 65%",
      transform:`scale(${1.17-f*.0035}) translateX(${f*.027}%)`}}/>
  </AbsoluteFill>;
}

function Film({portrait}) {
  return <AbsoluteFill style={{backgroundColor:ink}}>
    <style>{`
      @font-face{font-family:Instrument;src:url("${staticFile("fonts/InstrumentSerif-Italic.ttf")}");font-style:italic}
      @font-face{font-family:Inter;src:url("${staticFile("fonts/Inter.ttf")}");font-weight:100 900}
    `}</style>
    <Sequence from={0} durationInFrames={120}><ProductShot mode="send" portrait={portrait}/></Sequence>
    <Sequence from={0} durationInFrames={26}><TitleOverHarbor portrait={portrait} opening/></Sequence>
    <Sequence from={120} durationInFrames={105}><Crossing portrait={portrait}/></Sequence>
    <Sequence from={225} durationInFrames={30}><Arrival portrait={portrait}/></Sequence>
    <Sequence from={255} durationInFrames={120}><ProductShot mode="receipt" portrait={portrait}/></Sequence>
    <Sequence from={375} durationInFrames={105}><TitleOverHarbor portrait={portrait}/></Sequence>
    <Audio src={staticFile(portrait?"sound-vertical.wav":"sound-wide.wav")}/>
  </AbsoluteFill>;
}
function Root() {
  return <>{[false,true].map(portrait=><Composition key={String(portrait)}
    id={portrait?"Teaser":"Launch"} component={Film} width={portrait?720:1280}
    height={portrait?1280:720} durationInFrames={480} fps={30} defaultProps={{portrait}}/>)}</>;
}
registerRoot(Root);
