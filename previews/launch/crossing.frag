#version 300 es
precision highp float;
uniform sampler2D plate;
uniform float filmTime;
out vec4 color;

// The tracing coordinates are measured on an 836 by 471 reference of crossing.jpg.
const vec2 size = vec2(836,471);
const float pi = 3.14159265;
const vec2 silhouette[28] = vec2[](
    vec2(215,304),vec2(216,271),vec2(237,249),vec2(280,235),vec2(366,230),
    vec2(348,195),vec2(340,174),vec2(367,157),vec2(416,158),vec2(468,192),
    vec2(503,172),vec2(469,160),vec2(466,133),vec2(446,104),vec2(427,20),
    vec2(442,12),vec2(501,39),vec2(575,18),vec2(592,-26),vec2(632,-28),
    vec2(636,75),vec2(662,105),vec2(649,146),vec2(609,178),vec2(652,223),
    vec2(681,285),vec2(795,318),vec2(750,506)
);

float distanceToEdge(vec2 p, vec2 a, vec2 b) {
    vec2 d = b-a;
    return length(p-a-clamp(dot(p-a,d)/dot(d,d),0.0,1.0)*d);
}

float boatMask(vec2 p) {
    // Trace the lower hull separately; the foam along its underside belongs to the sea.
    vec2 previous = vec2(215,304);
    float edge = 1000.0;
    bool inside = false;
    for (int i=0;i<34;i++) {
        vec2 next;
        if (i<28) next=silhouette[i];
        else if (i==28) next=vec2(607,482);
        else if (i==29) next=vec2(495,451);
        else if (i==30) next=vec2(370,423);
        else if (i==31) next=vec2(288,384);
        else if (i==32) next=vec2(237,350);
        else next=vec2(215,304);
        if (i>0) {
            edge=min(edge,distanceToEdge(p,previous,next));
            if ((previous.y>p.y)!=(next.y>p.y) &&
                p.x<(next.x-previous.x)*(p.y-previous.y)/(next.y-previous.y)+previous.x) inside=!inside;
        }
        previous=next;
    }
    // Feather into nearby background texture so the original subject never ghosts.
    float mainHull = 1.0-smoothstep(2.0,22.0,inside ? -edge : edge);
    float lantern = 1.0-smoothstep(1.0,1.65,length((p-vec2(732,275))/vec2(28,58)));
    return max(mainHull,lantern);
}

float region(vec2 p, vec2 center, vec2 radius) {
    return 1.0-smoothstep(0.76,1.18,length((p-center)/radius));
}

vec2 rotateAround(vec2 p, vec2 anchor, float angle) {
    float c=cos(angle), s=sin(angle);
    vec2 d=p-anchor;
    return anchor + vec2(c*d.x-s*d.y,s*d.x+c*d.y);
}

vec2 blink(vec2 p, vec2 center, vec2 radii, float tilt, float closure) {
    vec2 local=rotateAround(p,center,-tilt)-center;
    float along=abs(local.x/radii.x);
    float lid=closure*(1.0-smoothstep(0.50,1.10,along));
    float halfOpening=radii.y*(1.0-lid*0.96);
    float y=abs(local.y);
    // Squeeze the eye itself to a thin line. Skin on both sides slides into the opening.
    float sourceY = y<halfOpening ? y*radii.y/halfOpening :
        y + (radii.y-halfOpening)*(1.0-smoothstep(halfOpening,2.8*radii.y,y));
    local.y=sign(local.y)*sourceY;
    return rotateAround(center+local,center,tilt);
}

void main() {
    float t=filmTime;
    vec2 frame=vec2(gl_FragCoord.x/1280.0,1.0-gl_FragCoord.y/720.0);
    float progress=smoothstep(0.0,3.48,t);
    vec2 p=(frame*size-vec2(498,228))/(1.045+0.036*progress)+vec2(498,228);
    p+=vec2(-6.0+12.0*progress,1.2*sin(t*1.65));

    float boat=boatMask(p);
    float roll=0.013*sin(2.45*t-0.8)+0.004*sin(4.8*t+0.2);
    vec2 onboard=rotateAround(p,vec2(495,348),-roll);
    onboard-=vec2(3.3*sin(2.03*t),3.9*sin(2.45*t+0.45));
    vec2 subject=onboard;
    float head=region(onboard,vec2(545,78),vec2(126,112));
    float glance=smoothstep(0.35,1.42,t)-0.63*smoothstep(1.9,2.96,t);
    subject=mix(subject,rotateAround(onboard,vec2(552,174),0.036*glance+0.011*sin(2.05*t)),head);
    // The stems stay at the coat; only the brushed tip lags the movement of the hull.
    float tail=region(onboard,vec2(392,198),vec2(66,64));
    subject=mix(subject,rotateAround(subject,vec2(460,253),0.048*sin(3.1*t-0.8)),tail);
    float closure=smoothstep(1.52,1.62,t)*(1.0-smoothstep(1.65,1.80,t));
    subject=blink(subject,vec2(542,113),vec2(13,4.2),-0.14,closure);
    subject=blink(subject,vec2(615,99),vec2(9,3.6),-0.27,closure);

    // Perspective compresses distant waves and increases both orbital radius and
    // wavelength in the foreground. Preserve the stone quay on the upper right.
    float depth=clamp((p.y-231.0)/241.0,0.0,1.0);
    float water=smoothstep(226.0,253.0,p.y)*(
        1.0-smoothstep(674.0,720.0,p.x)*(1.0-smoothstep(308.0,343.0,p.y)));
    float phase=0.061*p.x+59.0*log(1.0+max(0.0,p.y-223.0)/75.0);
    float crossWave=0.035*p.x-0.107*p.y+0.75*sin(0.018*p.x);
    vec2 drift=vec2((1.9+4.8*depth)*sin(phase-3.9*t)+2.1*sin(crossWave+2.85*t),
                    (0.65+1.5*depth)*cos(phase-3.9*t)+1.15*sin(0.7*phase+crossWave-3.2*t));
    float wake=region(p,vec2(237,341),vec2(201,98))+0.58*region(p,vec2(452,454),vec2(196,46));
    drift+=wake*vec2(3.7*sin(0.084*p.x+0.115*p.y-5.1*t),1.7*cos(0.069*p.x-0.125*p.y+5.4*t));
    vec2 samplePoint=mix(p+drift*water,subject,boat);
    vec3 rgb=texture(plate,samplePoint/size).rgb;
    float shimmer=sin(phase-3.9*t)*0.045+sin(crossWave+2.85*t)*0.027;
    rgb*=1.0+shimmer*water*(1.0-boat)*smoothstep(0.11,0.68,dot(rgb,vec3(0.21,0.72,0.07)));
    color=vec4(rgb,1.0);
}
