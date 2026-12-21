import React from "react";
import {AbsoluteFill, Composition, Img, Easing, interpolate, registerRoot, staticFile, useCurrentFrame} from "remotion";

function Demo(){
 const frame=useCurrentFrame();
 const ease=(start,end)=>interpolate(frame,[start,end],[0,1],{extrapolateLeft:"clamp",extrapolateRight:"clamp",easing:Easing.bezier(.24,.84,.25,1)});
 const shelf=ease(30,52)-ease(158,173);
 const camera=ease(67,110)-ease(156,192);
 const note=ease(166,190)-ease(296,320);
 const shortcut=ease(0,12)-ease(41,53);
 const paste=ease(190,203)-ease(226,241);
 const cursor=ease(65,123);
 const hit=ease(130,134)-ease(135,142)+ease(144,148)-ease(149,155);
 const reveal=ease(210,225);
 return <AbsoluteFill style={{fontFamily:"-apple-system, BlinkMacSystemFont, Arial",background:"#ff6841",color:"white"}}>
  <AbsoluteFill style={{transformOrigin:"74% 86%",transform:`scale(${1+camera*.83})`}}>
   <Img src={staticFile("wall.svg")} style={{width:"100%"}}/>
   <div style={{position:'absolute',top:0,width:'100%',padding:'13px 26px',display:'flex',alignItems:'center',fontSize:19,gap:27,background:'#6d17301a'}}>
    <svg width="21" height="22" viewBox="0 0 24 24" fill="white"><path d="M17 0c0 3-2 5-5 5 0-3 2-5 5-5M12 7c4-2 7-2 9 1-4 2-4 8 0 9-5 11-6 4-12 6C4 26-1 11 4 7q3-3 8 0"/></svg>
    <b>{frame<165?'Finder':'Notes'}</b>File　Edit　View　Go　Window　Help
    <span style={{marginLeft:"auto"}}>⌘　　 91%　　 Tue 9:41 AM</span>
   </div>
   <div style={{position:"absolute",left:325,top:192,width:950,height:595,borderRadius:30,padding:60,color:'#222',background:'white',boxShadow:'0 35px 100px #55091866',opacity:note,transform:`translateY(${(1-note)*75}px) scale(${.88+note*.12})`}}>
    <div style={{display:'flex',gap:10,margin:'-32px 0 62px -30px'}}>{['#ff605c','#ffbd44','#00ca4e'].map(c=><i key={c} style={{width:19,height:19,borderRadius:'50%',background:c}}/>)}</div>
    <div style={{fontSize:62,fontWeight:700,letterSpacing:-2}}>Weekend plans</div>
    <p style={{fontSize:35}}>Saturday · Meet at the ferry terminal.</p>
    <div style={{fontSize:35,display:'inline-block',background:`rgba(255,219,76,${.5*(reveal-ease(250,283))})`,borderRight:'3px solid #e0a41b',paddingRight:4}}>{frame>=210?'The ferry leaves from Gate B at 10:15.':''}</div>
   </div>
   <div style={{position:'absolute',left:12,bottom:15,width:1576,transform:`translateY(${(1-shelf)*370}px)`,borderRadius:26,boxShadow:'0 12px 40px #570b2133'}}>
    <Img style={{width:'100%',display:'block',opacity:.96}} src={staticFile(frame<131?'shelf-0.png':'shelf-4.png')}/>
   </div>
   <svg width="36" height="48" viewBox="0 0 36 48" style={{position:'absolute',left:695+cursor*445,top:515+cursor*323,opacity:ease(57,69)-ease(155,169),transform:`scale(${1-hit*.21})`,filter:"drop-shadow(0 2px 3px #0004)"}}><path d="M3 3L3 39 12 30 20 46 28 42 20 27 34 27Z" stroke="white" strokeWidth="3" fill="black"/></svg>
  </AbsoluteFill>
  {[[shortcut,'⌘ ⇧ V',430],[paste,'⌘ V',680]].map(([amount,keys,y])=><div key={keys} style={{position:'absolute',top:y,width:'100%',display:'flex',justifyContent:'center',opacity:amount,transform:`scale(${.87+.13*amount})`,gap:14}}>{keys.split(' ').map(key=><div key={key} style={{background:'#221320df',borderRadius:24,width:116,height:116,textAlign:'center',lineHeight:'116px',fontSize:64,fontWeight:500,boxShadow:'inset 0 2px 2px #fff6,0 8px 0 #28111b,0 18px 30px #54152744'}}>{key}</div>)}</div>)}
 </AbsoluteFill>
}
registerRoot(()=> <Composition id="Clipboard" component={Demo} durationInFrames={324} fps={30} width={1600} height={1000}/>);
