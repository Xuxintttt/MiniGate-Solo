import AppKit
import Metal
import QuartzCore

// Positions are normalized to the expanding cloud, not to the window. RGB
// are three dye densities. They influence the trajectories of the grains.
// The fourth channel is a colder, absorbing dust lane.
private let nebulaSource = """
#include <metal_stdlib>
using namespace metal;
struct Params {
    float4 time;   // phase, step, signed live ink amount, seconds
    float4 coda;   // return cue, last grains, reveal start, reveal end
    float4 frame;  // target width/height in pixels, screen-space flight origin
    float4 view;   // size of render surface, top left of panel, all in pixels
    float4 grid;   // columns, rows, has pigment buffer, pure-particle audit
    float4 cloud;  // projected center and size in target coordinates
};
constexpr sampler edge(coord::normalized, address::clamp_to_zero,filter::linear);
constexpr sampler repeat3(coord::normalized, address::repeat,filter::linear);
inline uint mixBits(uint x) {
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; return x^(x>>16);
}
inline float rand01(uint i) {return float(mixBits(i)>>8)*(1.0f/16777216.0f);}
inline float bell(float3 p) { return exp(-dot(p,p)); }
inline float bell2(float2 p) {return exp(-dot(p,p));}
inline float3 spinZ(float3 p, float angle) {
    float s=sin(angle), c=cos(angle);
    return float3(p.x*c-p.y*s,p.x*s+p.y*c,p.z);
}
kernel void scatter(texture3d<half,access::write> grain [[texture(0)]],
                    uint3 g [[thread_position_in_grid]]) {
    uint i=g.x+64*(g.y+64*g.z);
    grain.write(half4(rand01(i),rand01(i+262144),rand01(i+524288),rand01(i+786432)),g);
}
inline float3 noise3(texture3d<half> lut,float3 p) {
    return float3(lut.sample(repeat3,p*(1.0/64.0)).xyz)-0.5;
}
// Differential rotation, shear in depth and local eddies. The two
// countercurrents shift as the core breathes. No per-colour rotations.
inline float3 flow(float3 p,float t) {
    float3 a=p-float3(-.23+.12*sin(2.7*t),.13*cos(2.4*t),.09);
    float3 b=p-float3(.29*cos(2.2*t),-.26+.09*t,-.14);
    float3 v=cross(float3(.74,-.25,1.60),p)*exp(-1.45*dot(p,p));
    v+=cross(float3(-1.92,1.7,2.67),a)*exp(-11.*dot(a,a));
    v+=cross(float3(1.5,1.01,-4.46),b)*exp(-12.*dot(b,b));
    float3 u=p.yzx*6.2+p.zxy*3.1+float3(1.3,-1.7,.89)*t;
    v+=.143*sin(u)+.085*cos(p.zxy*11.-p.yzx*4.-t*1.85)
       +.047*sin(p.yzx*21.+p.zxy*7.6+t*2.1);
    float r=length(p);
    v+=p*(.19*sin(7.6*t-5.8*r+.3)+.10*cos(4.6*t+2.1*p.y));
    // A compressive tide gathers a bridge of gas, then releases it
    // sideways as the two streams stretch into the long bands of the UI.
    float surge=sin(5.7*t-2.1*r+.4);
    v+=float3(.39*p.y,-.56*p.x,.32*p.x)*surge;
    v+=float3(-.32*p.x,.46*p.y,-.23*p.z)*cos(t*4.91+2.4*p.z);
    v+=float3(.57*p.x,-.87*p.y,-.19*p.z)*smoothstep(1.38,2.13,t);
    v-=p*(.88*smoothstep(.68,.97,r));
    return v;
}
kernel void seed(texture3d<half,access::write> dst [[texture(0)]],
                 texture3d<half> lut [[texture(1)]], uint3 g [[thread_position_in_grid]]) {
    float3 p=(float3(g)+.5)/float3(dst.get_width(),dst.get_height(),dst.get_depth())*2.-1.;
    float3 n=noise3(lut,p*3.4+13.);
    float3 m=noise3(lut,p*8.2+2.*n);
    float3 f=noise3(lut,p*21.+1.8*m);
    float3 q=p+.197*n+.098*m+.044*f;
    float grain=exp((1.25*m.y+1.35*n.x+.91*f.z));
    float3 u=spinZ(q,.49);
    u.z+=.11*sin(7.*u.x+3.*u.y);
    float ice=bell((q-float3(-.31,-.03,.05))/float3(.27,.48,.27))
             +.75*bell((q-float3(-.11,-.36,-.07))/float3(.24,.21,.24))
             +.65*bell((q-float3(.05,.36,-.12))/float3(.37,.23,.16));
    float rose=bell((q-float3(.24,.15,-.04))/float3(.37,.37,.29))
             +.95*bell((q-float3(.35,-.29,.19))/float3(.19,.22,.16))
             +.85*bell((q-float3(-.23,.28,.13))/float3(.27,.2,.18));
    float pearl=bell(u/float3(.327,.117,.13))
             +.33*bell((q-float3(.42,.02,-.07))/float3(.13,.2,.14));
    float ridge=abs(sin(12.*u.y+3.6*cos(6.*u.x)+5.*n.y+2.2*m.x+f.z));
    float dust=bell(q/float3(.68,.54,.32))*smoothstep(.48,.92,ridge);
    float4 dye=float4(ice,rose,pearl,dust)*grain;
    dye.xyz*=.5+1.6*pow(1.-ridge,2.);
    dst.write(half4(dye*(1.-smoothstep(.72,.98,length(p)))),g);
}
kernel void transport(texture3d<half> old [[texture(0)]],
                      texture3d<half,access::write> dst [[texture(1)]],
                      constant Params &p [[buffer(0)]],uint3 g [[thread_position_in_grid]]) {
    float3 uv=(float3(g)+.5)/float3(dst.get_width(),dst.get_height(),dst.get_depth());
    float3 q=uv*2.-1.;
    float t=p.time.x, dt=p.time.y;
    float3 v=flow(q,t);
    float3 back=uv-.5*dt*flow(q-.5*dt*v,t-.5*dt);
    half4 d=old.sample(edge,back);
    // A limited round-trip correction keeps stretched filaments from
    // turning into a uniform haze after a hundred trilinear resamplings.
    half4 e=old.sample(edge,uv)-.5h*(d+old.sample(edge,uv+.5*dt*v));
    d+=clamp(.57h*e,-.21h*d,.21h*d);
    dst.write(max(half4(0.),d),g);
}
inline float roundedBox(float2 p,float2 b,float r) {
    float2 d=abs(p)-b+r;
    return length(max(d,float2(0)))+min(max(d.x,d.y),0.0)-r;
}
// The real window can be off-centre. Feather only the available
// overscan, without making a hole at the final panel boundary.
inline float feather(float2 pixel,constant Params &u) {
    float2 pad=u.view.xy-u.view.zw-u.frame.xy;
    float2 left=(pixel+u.view.zw)/max(float2(1.),min(u.view.zw,u.frame.xy*.122));
    float2 right=(u.frame.xy+pad-pixel)/max(float2(1.),min(pad,u.frame.xy*.122));
    float2 margin=min(left,right);
    return smoothstep(0.,1.,min(margin.x,margin.y));
}

// Every grain has its own home in the application's image, original colour,
// depth and two controls of a curved path back from the turbulent volume.
// 64 bytes per grain. No backing image is sampled during the resolve pass.
struct Grain {
    float2 home;
    float2 loose;
    float2 guide;
    float2 key;
    half4 ink;
    half4 tint;
    float2 start;
    half4 enamel;
};
inline float settleTime(float2 uv) {
    float x=uv.x,y=uv.y;
    return 2.93+1.345*y+.060*sin(6.45*x+2.82*y)+.041*cos(11.2*x-5.1*y)
          +.019*sin(18.9*x+3.7*y);
}
inline float strength(float3 c) {
    return saturate(1.5*abs(dot(c,float3(.22,.66,.12))-.94)+.7*abs(c.b-c.r));
}

// All interpolations below operate on pigment carried by one material
// grain. The target is sampled once from the actual panel at startup.
inline float luma(float3 c) {return dot(c,float3(.2126,.7152,.0722));}
inline float chroma(float3 c) {return max(c.r,max(c.g,c.b))-min(c.r,min(c.g,c.b));}
inline float3 dyeLab(float3 srgb) {
    float3 c=select(pow((srgb+.055)/1.055,float3(2.4)),srgb/12.92,srgb<=.04045);
    float3 lms=float3(dot(c,float3(.41222147,.53633254,.05144599)),
                     dot(c,float3(.21190350,.68069955,.10739696)),
                     dot(c,float3(.08830246,.28171884,.62997870)));
    float3 p=pow(max(float3(0.),lms),float3(1./3.));
    return float3(dot(p,float3(.21045426,.79361779,-.00407205)),
                  dot(p,float3(1.9779985,-2.4285922,.45059371)),
                  dot(p,float3(.02590404,.78277177,-.80867577)));
}
inline float3 dyeRGB(float3 lab) {
    float3 p=lab.x+lab.y*float3(.39633778,-.10556135,-.08948418)+lab.z*float3(.21580376,-.06385417,-1.29148555);
    p=p*p*p;
    float3 c=saturate(float3(dot(p,float3(4.07674166,-3.30771159,.23096993)),
                            dot(p,float3(-1.268438,2.60975740,-.34131940)),
                            dot(p,float3(-.00419609,-.70341861,1.7076147))));
    return select(1.055*pow(c,float3(1./2.4))-.055,12.92*c,c<=.0031308);
}
inline float3 colourPath(float3 before,float3 after,float f) {
    if(f<=0.)return before;
    if(f>=1.)return after;
    float3 a=dyeLab(saturate(before)),b=dyeLab(saturate(after));
    float3 c=mix(a,b,f);
    float ca=length(a.yz),cb=length(b.yz);
    float desired=mix(ca,cb,f);
    float fade=4.*f*(1.-f);
    // A cool-to-gold crossing goes through a lit peach, not a grey band.
    float opposite=saturate((desired-length(c.yz))*11.);
    c.yz+=opposite*fade*float2(.053,.016);
    c.x+=opposite*fade*.049;
    c.yz*=1.+.18*fade;
    return dyeRGB(c);
}

// Pick a colour family from the final texel. Low-chroma paper is tinted by
// the nearest ink, so it can turn ivory without washing out its neighbours.
inline float3 underpaint(float3 goal,float3 nearby,float3 field,float grain) {
    float y=luma(goal), sat=chroma(goal);
    float pearl=smoothstep(.76,.943,y)*(1.-smoothstep(.068,.22,sat));
    float gold=smoothstep(.136,.39,goal.r-goal.b)*smoothstep(.45,.77,goal.g);
    float dark=1.-smoothstep(.26,.64,y);
    float3 iris=mix(float3(.22,.35,.824),float3(.64,.435,.896),
                    saturate(.48+field.y*1.28));
    float3 cool=mix(float3(.22,.813,1.),float3(.635,.493,.953),
                    saturate(.50+field.z*1.75));
    float3 warm=mix(float3(.97,.50,.61),float3(.993,.756,.301),
                    saturate(.50+field.x*1.74));
    float3 soft=mix(cool,warm,smoothstep(-.11,.21,field.x+field.y*.64));
    float3 dye=saturate((goal-y)*1.84+.74*y+.153);
    soft=mix(soft,float3(.525,.424,.897),smoothstep(.10,.45,field.y+field.z*.47));
    float3 pearlShift=mix(float3(.975,.943,.814),float3(.78,.92,1.),smoothstep(-.19,.26,field.y));
    soft=mix(soft,float3(.19,.801,.788),.60*smoothstep(.1,.38,field.z-field.x));
    float3 light=mix(soft,pearlShift,.13+.34*grain);
    light=mix(light,saturate((nearby-luma(nearby))*1.56+.65),
              .38*smoothstep(.10,.42,chroma(nearby)));
    float3 guide=mix(dye,cool,.38*(1.-smoothstep(.04,.41,sat)));
    guide=mix(guide,iris,.77*dark);
    guide=mix(guide,float3(1.,.702,.094),gold);
    guide=mix(guide,light,pearl);
    return saturate(guide);
}
inline float3 acquire(float3 source,float3 guide,float3 goal,float age,
                      float progress,float timeLeft,float grain,float depth,float patch) {
    float gray=chroma(goal),y=luma(goal);
    float paper=smoothstep(.80,.94,y)*(1.-smoothstep(.055,.20,gray));
    float rich=smoothstep(.17,.42,gray);
    float dark=1.-smoothstep(.23,.49,y);
    float variance=(grain-.5)*.16+depth*.12;
    float up=smoothstep(1.26+variance,2.18+variance,age);
    float influence=.72+.18*rich+.064*dark+.032*grain;
    float3 tint=colourPath(source,guide,up*influence);
    float f=smoothstep(-1.19+.34*paper-.102*rich+variance,
                        -.25+.14*paper-.08*rich,timeLeft);
    float bias=smoothstep(1.49+variance,2.73+variance,age);
    f=max(f,bias*(.12*paper+.53*dark+.445*rich));
    // All returners already carry their own hue when they bank around a gap.
    f=max(f,patch*smoothstep(.11,.64,progress)*.88);
    f=max(f,smoothstep(.41,.87,progress));
    return colourPath(tint,goal,saturate(f));
}
kernel void mill(device Grain *g [[buffer(1)]],constant Params &p [[buffer(0)]],
                 texture2d<half> goal [[texture(0)]],texture3d<half> lut [[texture(1)]],
                 texture2d<half> icon [[texture(2)]],
                 uint id [[thread_position_in_grid]]) {
    uint width=uint(p.grid.x),base=width*uint(p.grid.y);
    uint i=id%base, key=id*2719+73;
    float2 dice=float2(rand01(key),rand01(key+1));
    float2 home=(float2(i%width,i/width)+.5+.34*(dice-.5))/p.grid.xy;
    float3 ink=float3(goal.sample(edge,home).rgb);
    if(id>=base) {
        // Spend the last fifth on the shapes with the most information.
        // Extra samples follow thin lines, coloured edges and brush strokes.
        float best=-1.;
        for(uint j=0;j<5;j++){
            uint s=key+j*113;
            float2 u=float2(rand01(s+19),rand01(s+20));
            u=clamp(u,.5/p.grid.xy,1.-.5/p.grid.xy);
            float3 a=float3(goal.sample(edge,u).rgb);
            float3 b=float3(goal.sample(edge,u+float2(.58,-.47)/p.grid.xy).rgb);
            float score=length(a-b)+.12*strength(a);
            if(score>best){home=u;ink=a;best=score;}
        }
    }
    float2 seed=dice-.5;
    float z=rand01(key+2)-.5;
    float3 q=float3((home-.5)*1.43,z*.58);
    float3 eddy=flow(float3(q.xy,z*.38),1.84);
    float3 n=noise3(lut,q*3.04+eddy*.38);
    float3 r=noise3(lut,q*7.38+n);
    float2 drift=float2(.177,-.064)*sin(q.y*5.8+z*1.84+q.x*1.07);
    float2 loose=home+drift+.32*eddy.xy+.16*n.xy+.088*r.xy+seed*float2(.136,.11);
    loose.y=mix(loose.y,home.y,.43)+.087;
    loose.x=.5+.51*sin(2.12*(loose.x-.5));
    loose.y=.51+.50*sin(2.23*(loose.y-.5));
    float2 guide=float2(.20*(n.x+eddy.y)+.030*seed.y,.146*(n.y-eddy.x)+.041*seed.x);
    float2 aim=home+.31*(loose-home)+guide;
    float timer=(rand01(key+3)-.5)*.089+.070*n.z+.028*r.x;
    // One-time local colour sampling gives the pale paper neighbouring
    // notes of ochre, violet and blue before the grains settle to ivory.
    float3 neighbour=ink;
    float rank=chroma(ink);
    for(uint k=0;k<5;k++){
        float a=float(k)*2.39996+.76*n.x;
        float2 ofs=float2(cos(a),sin(a))*(.024+.017*float(k));
        float3 choice=float3(goal.sample(edge,clamp(home+ofs,float2(.001),float2(.999))).rgb);
        float score=chroma(choice);
        if(score>rank){neighbour=choice;rank=score;}
    }
    float3 tint=underpaint(ink,neighbour,n+.47*r,rand01(key+724));
    Grain a;
    a.home=home;
    a.loose=loose;
    a.guide=aim;
    a.key=float2(z,settleTime(home)+timer);
    a.ink=half4(half3(ink),id<base ? 1.h:.54h);
    a.tint=half4(half3(tint),half(rand01(key+5)));
    // The same addressable grain is sampled at both ends just once.
    // Stratify on the icon as well. Reuse transparent corner samples
    // inside the painted lobe so every home has visible material.
    float2 tile=(float2(i%width,i/width)+.5+.60*(dice-.5))/p.grid.xy;
    if(id>=base)tile=float2(rand01(key+801),rand01(key+802));
    float4 c=float4(icon.sample(edge,tile));
    if(c.a<.25){
        tile=.142+.716*float2(rand01(key+803),rand01(key+804));
        c=float4(icon.sample(edge,tile));
    }
    a.start=2.*tile-1.;
    a.enamel=half4(half3(c.rgb/max(c.a,.01)),half(c.a));
    g[id]=a;
}
struct PowderPoint {
    float4 position [[position]];
    float diameter [[point_size]];
    half4 ink;
    float focus;
    float2 direction;
    float stretch;
    float aloft;
};
vertex PowderPoint returnHome(uint id [[vertex_id]], device const Grain *g [[buffer(1)]],
                              constant Params &p [[buffer(0)]], texture3d<half> gas [[texture(0)]],
                              texture2d<half,access::read> plan [[texture(1)]],
                              texture2d<half> currentPage [[texture(2)]]) {
    Grain a=g[id];
    float t=p.time.w;
    float z=a.key.x;
    float duration=.79+.19*(z+.5)+.081*float(a.tint.a);
    float progress=saturate(1.+(t-a.key.y)/duration);
    float lock=progress*progress*(3.-2.*progress);
    float left=1.-lock;
    float3 q=float3((a.loose-.5)*1.21,z);
    float3 v=flow(float3(q.xy,q.z*.55),t-.32);
    float2 source=a.loose+v.xy*.14+z*.085*float2(sin(t*3.2),cos(2.91*t));
    float2 bend=left*left*source+2.*left*lock*a.guide+lock*lock*a.home;
    float2 axis=a.loose-a.home;
    float2 transverse=float2(axis.y,-axis.x);
    float arc=4.*left*lock;
    float2 uv=bend+arc*(transverse*(.43+.37*z)+v.xy*.084);
    uv+=left*float2(.047,.032)*sin(float2(8.,6.)*t+a.home.yx*18.+z*4.7);
    // Open the compact badge from its rim. A sheet of neighbouring
    // grains rolls into the volume; the core departs a little later.
    // Match position *and* speed to the continuing return path.
    float3 enamel=float3(a.enamel.rgb);
    float rad=length(a.start);
    float brilliance=smoothstep(.26,.87,max(enamel.g,enamel.r));
    float2 origin=p.cloud.xy/p.frame.xy;
    float2 start=(p.cloud.xy+p.cloud.zw*a.start)/p.frame.xy;
    float2 wind=float2(.5,.415)-origin;
    float2 dir=length(wind)>.112 ? normalize(wind):normalize(float2(.96,-.24));
    float2 across=float2(-dir.y,dir.x);
    float along=dot(a.start,dir), crossWind=dot(a.start,across);
    float curl=sin(5.8*crossWind+.83*along+.6*z);
    float gust=.34-.275*along+.057*curl+.071*z+.054*(float(a.tint.w)-.5);
    float release=max(.024,gust+.025*brilliance);
    float flight=max(0.,t-release);
    float depart=smoothstep(0.,.46+.13*z,flight);
    float moving=smoothstep(0.,.71,flight);
    // Stay in the moving sand until this specific grain is drawn home.
    float bridge=smoothstep(.04,.66,progress);
    float air=smoothstep(.48,1.25,t);
    float dance=smoothstep(.54,2.32,t);
    float depth=.41*z;
    float foldDensity=1.;
    float2 birth=a.start;
    float2 curlVelocity=float2(0.);
    if(bridge<1.) {
        float3 seed=float3(a.start.x,a.start.y,.40*z);
        float3 eddy=flow(seed,.51*t);
        float3 slip=flow(seed+.16*eddy,.51*t+.23);
        float2 tangent=float2(-a.start.y,a.start.x);
        float shear=sin(3.68*seed.y+4.47*seed.x+.83*z+1.31*t);
        float pulse=cos(5.84*seed.x-3.87*seed.y+.75*t);
        curlVelocity=.52*slip.xy+.27*eddy.xy+.17*tangent*shear;
        float2 broad=.088*float2(shear,pulse)+.043*float2(eddy.y,-eddy.x);
        float2 vapour=float2(rand01(id+193661),rand01(id+500911))-.5;
        float wisp=pow(float(a.tint.w),3.8);
        // A smooth radial tangent keeps the two axes continuous through
        // the pearl centre. Farther out, the velocity field shears the rim.
        float2 fibre=a.start*rsqrt(.038+dot(a.start,a.start))+.28*eddy.xy;
        float2 feather=depart*(.025+.14*depart)*vapour;
        birth+=.035*moving*eddy.xy;
        birth+=depart*(curlVelocity*(.48+.19*t)+broad+.072*z*tangent);
        birth+=depart*(.058+.227*wisp)*fibre*smoothstep(.028,.46,rad)+feather;
        // Move the actual powder through the old velocity field.
        // Air affects positions and optical thickness, never painted light.
        float3 parcel=float3(birth*.76,.64*z);
        float life=max(0.,t-.566);
        float dt=life*.121;
        if(life>.001) {
            for(int k=0;k<5;k++) {
                float age=.39+dt*float(k);
                float3 velocity=flow(parcel,age);
                parcel+=dt*velocity;
                parcel+=dt*.051*sin(12.*parcel.yzx+float3(1.9,1.1,-.91)*age);
                if(k==4) curlVelocity+=velocity.xy;
            }
        }
        parcel.xy+=float2(-.095*sin(2.1*life),.112*cos(life*2.4))*parcel.z;
        // Keep a deep interior and an airy, irregular outside edge.
        float mist=smoothstep(.61,1.99,t);
        float depthSpread=.46*z+.18*shear+.31*(wisp-.18);
        float2 stream=(a.start+.26*curlVelocity);
        float2 bendPos=parcel.xy*(1.085-.16*dance+.30*depthSpread);
        bendPos=mix(bendPos,stream,.24*mist);
        float orbit=.07*sin(5.1*parcel.y+4.3*parcel.x+t*2.24);
        bendPos+=mist*(float2(orbit,.079*cos(6.2*parcel.x-3.5*parcel.y+1.52*t))+
                       .24*vapour+.119*float2(slip.y,eddy.x));
        float depthFactor=clamp(.70+.51*z+.16*shear+.31*wisp,.36,1.3);
        bendPos*=mix(1.,depthFactor,mist);
        birth=mix(birth,bendPos,air);
        depth=mix(depth,parcel.z,air);
        birth/=1.+.36*depth*depart;
        // A finite gust lifts the powder in unequal streamlines. The icon
        // stays in place until each contour is reached. Its leading grains
        // turn over in a bow while the last ones still form a sharp rim.
        float2 tongue=dir*(.14+.106*wisp+.069*z)+across*(.05*curl+.022*shear);
        float2 stream1=start+tongue+float2(0.,-.045);
        float2 resting=float2(.5,.477)+birth*float2(.682,.723);
        float transit=1.43+.33*z+.113*shear-.12*wisp+.044*crossWind;
        float w=saturate(flight/transit);
        float h=w*w*(3.-2.*w);
        float r=1.-w;
        float ribbon=.23*curl+.098*shear+.24*z-.047*crossWind;
        float2 turn=mix(float2(.5,.37),resting,.42)+across*ribbon+
                    dir*(.082*shear+.084*wisp);
        float2 fromIcon=start*r*r*r+stream1*(3.*w*r*r)+turn*(3.*w*w*r)+resting*w*w*w;
        fromIcon=mix(fromIcon,resting,smoothstep(.55,1.,w));
        float surge=4.*w*r;
        float2 eddies=curlVelocity*.117+slip.xy*.043+
            across*(.061*sin(5.8*w+4.3*seed.y+.9*z)+.027*sin(8.1*seed.x+4.2*w+z));
        fromIcon+=eddies*(surge*surge);
        fromIcon+=vapour*(surge*(.057+.094*wisp));
        if(w<1.) curlVelocity=mix(dir*.58+across*ribbon,curlVelocity,h);
        float2 route=uv-fromIcon;
        float2 bow=float2(-route.y,route.x)*(.188+.07*z);
        uv=mix(fromIcon,uv,bridge)+bow*(4.*bridge*(1.-bridge));
        float3 lobe=float3(gas.sample(edge,float3(.5+.50*parcel.xy,.5+.29*depth),level(0.)).rgb);
        foldDensity=saturate(.78*lobe.x+.80*lobe.y+1.32*lobe.z);
    }
    // Once the badge has peeled away, fine strokes share a short current
    // with neighbouring grains of related hue. The current approaches the
    // exact source coordinates and is zero before the final landing.
    // Recolour every grain at its own landing texel using the current
    // frame, even after it has stopped moving. The live CARenderer texture
    // uses a bottom-left origin. The offline sRGB atlas is top-left.
    if(p.time.z!=0.) {
        float2 lookup=float2(a.home.x,p.time.z<0. ? 1.-a.home.y:a.home.y);
        float3 current=float3(currentPage.sample(edge,lookup,level(0.)).rgb);
        a.ink.rgb=half3(mix(float3(a.ink.rgb),current,abs(p.time.z)));
    }
    float3 swatch=float3(a.ink.rgb);
    float warm=smoothstep(.09,.38,swatch.r-swatch.b);
    float cool=smoothstep(.075,.31,swatch.b-swatch.r);
    float darkLine=1.-smoothstep(.22,.45,luma(swatch));
    float colour=smoothstep(.105,.36,chroma(swatch));
    float passBand=smoothstep(1.27,2.35,t)*(1.-smoothstep(.52,.93,progress));
    float2 span=a.home-uv;
    float2 ribbon=float2(-span.y,span.x);
    float bendAngle=.15*(warm-cool)+.073*sin(6.*a.home.x+3.*a.home.y+.86*z);
    float flowWeight=.052+.347*colour+.14*darkLine;
    uv+=passBand*flowWeight*(span+bendAngle*ribbon);
    // Keep a single cohort in flight. The distance into each torn patch
    // sets its local filling order. The same plan is shared by all frames.
    uint2 dims=uint2(p.grid.xy);
    uint2 cell=min(uint2(saturate(a.home)*p.grid.xy),dims-1);
    float4 mark=float4(plan.read(cell));
    float later=mark.r>0. ? 1.:0.;
    float pass=0., takeoff=0.;
    float2 heading=float2(1.,0.);
    float2 waiting=uv;
    if(later>0. && progress>.10) {
        float2 hub=mark.gb;
        float phase=mark.w*6.2831853;
        float2 towards=float2(.5,.52)-hub;
        float angle=atan2(towards.y,towards.x)+.55*sin(phase*3.);
        heading=float2(cos(angle),sin(angle));
        float2 normal=float2(-heading.y,heading.x);
        float a0=rand01(id+73213u);
        float a1=rand01(id+82811u);
        float a2=rand01(id+63412u);
        float sweep=.18*hub.y+.055*mark.w;
        float begin=p.coda.x+sweep+.080*(a0-.5)+.02*sin(phase*2.);
        float stride=.051*sin(14.*a.home.x+7.9*a.home.y+phase);
        float end=p.coda.x+.645+sweep+.13*mark.r+.054*(a1-.5)+stride;
        pass=smoothstep(begin,end,t);
        takeoff=smoothstep(.18,.84,progress);
        float radial=.017+.117*a0+.05*(a2-.5);
        float w=1.76*t+phase+.88*z+3.5*a0;
        float2 arc=heading*(radial+.026*sin(w*1.7))+
                   normal*(.026*cos(w*1.33)+.105*(a1-.5)+.035*z);
        float2 bank=hub+arc+.73*(a.home-hub);
        bank=clamp(bank,float2(.008),float2(.992));
        float2 turn=normal*(.066*sin(w+phase)+.053*(a2-.5))+
                          heading*(.033*mark.r-.018*a0);
        float fold=pass*(1.-pass)*4.;
        waiting=mix(bank,a.home,pass)+fold*turn;
        // Compress the curve at both ends. No reset when the second
        // current takes over, and velocity goes to zero at the destination.
        uv=mix(uv,waiting,takeoff);
    }
    float pooled=mix(lock,pass,later*takeoff);
    float suspended=later*takeoff*(1.-smoothstep(.72,1.,pass));
    float textureKeep=1.-smoothstep(p.coda.x+.64,p.coda.y+.115,t);
    float2 scatterDir=float2(rand01(id+17334u),rand01(id+243906u))-.5;
    float2 bristle=.055*float2(sin(2.4*t+z*6.+a.home.y*37.),cos(2.2*t+z*4.+a.home.x*34.));
    uv+=((scatterDir*.285+bristle)/p.grid.xy)*(pooled*textureKeep);

    float2 pixel=p.view.zw+uv*p.frame.xy;
    float2 clip=pixel/p.view.xy;
    float arrival=t-settleTime(uv);
    float move=1.-smoothstep(.605,1.,progress);
    float3 d=float3(gas.sample(edge,float3(.5+(a.loose-.5)*.59,.46+.52*z),level(0.)).xyz);
    float heat=saturate(dot(d,float3(.69,.69,1.4)));
    // a.tint stores the route of the pigment, never a position-based split.
    float3 pigment=float3(a.ink.rgb);
    float focus=smoothstep(.62,.986,progress);
    float intensity=pow(float(a.tint.w),2.8);
    float travel=smoothstep(.18,.63,progress);
    float presence=travel*(1.-smoothstep(-.074,.05,arrival)*move);
    float mass=mix((.068+intensity*1.02)*(.38+.60*heat+.21*arc),1.,focus);
    mass*=float(a.ink.a)*presence;
    float3 dye;
    // Blue, red and gold micro-strokes separate from the same moving
    // eddies before their paths narrow into a destination.
    float stroke=strength(pigment);
    mass*=mix(.80+stroke*.70,1.,focus);
    float pitch=p.frame.x/p.grid.x;
    float airborne=1.55+2.10*intensity+.82*(z+.5);
    float dia=mix(airborne*clamp(p.frame.x/942.,.81,1.67),max(2.51,pitch*2.45),focus);
    if (id>=uint(p.grid.x*p.grid.y))dia*=.83;
    // Cool and warm pigments keep their colour identities in the cloud.
    float casting=smoothstep(.018,.58,flight);
    float shedding=smoothstep(.08,.82,flight);
    float3 original=enamel+float3(.053,.044,.022)*brilliance*
                        smoothstep(.0,.117,flight)*(1.-smoothstep(.15,.30,flight));
    float blue=smoothstep(-.15,.37,-a.start.x-.54*a.start.y+.17*z);
    float3 veilColor=mix(float3(1.,.29,.52),float3(.11,.71,1.),blue);
    float centerLight=exp(-9.*rad*rad);
    float3 blueInk=mix(float3(.20,.42,.91),float3(.44,.85,1.),.38+.61*intensity);
    float3 pinkInk=mix(float3(.88,.22,.52),float3(1.,.62,.73),.22+.73*intensity);
    float3 ion=mix(pinkInk,blueInk,blue);
    ion=mix(ion,veilColor,.23);
    float paperWhite=smoothstep(.74,.975,min(enamel.r,enamel.g));
    float pearl=saturate(.48*centerLight+.66*paperWhite);
    ion=mix(ion,float3(.995,.86,.75),pearl);
    ion=mix(ion,enamel,.18*brilliance);
    float facing=saturate(.59-depth*.73);
    ion*=.79+.185*facing+.10*foldDensity;
    float3 dye0=mix(original,ion,depart);
    float intensityScale=mix(.66,1.13,foldDensity);
    float dry=(.38+1.15*intensity)*intensityScale*(.78+.38*facing);
    dry*=.37+.86*brilliance+.29*pearl;
    float compact=mix(.73*float(a.enamel.a),dry,shedding);
    compact*=mix(1.,.26+.74*brilliance,casting*(1.-shedding));
    // Preserve coherent moving pigment down to an individual grain.
    float dissolve=smoothstep(.17,.57,progress);
    float driftMass=compact*(1.-dissolve)*(1.-smoothstep(-.45,-.092,arrival));
    mass+=driftMass;
    float tiny=clamp(1.55*p.frame.x/942.,1.3,2.8);
    float dotPitch=clamp(p.frame.x/942.,.83,2.05);
    float size=mix(tiny+.46*intensity*depart, dotPitch*(4.91+2.04*intensity+1.09*facing),
                   smoothstep(.09,1.37,flight));
    dia=mix(size,dia,dissolve);
    // This path is continuous in time and depends on this grain's own
    // sampled destination, including its luminance and saturation.
    float relative=t-a.key.y;
    float3 pigmentColor=acquire(dye0,float3(a.tint.rgb),pigment,t,progress,
                                 relative,float(a.tint.w),z,later);
    float vivid=smoothstep(.16,.44,chroma(pigment));
    float paper=smoothstep(.78,.946,luma(pigment))*(1.-smoothstep(.055,.215,chroma(pigment)));
    float line=1.-smoothstep(.28,.52,luma(pigment));
    float separating=smoothstep(1.20,2.15,t)*(1.-smoothstep(.54,.89,progress));
    // Make small gold, blue and red strokes legible beside broad areas of
    // light paper. Release this weighting completely at the landing point.
    mass*=mix(1.,.95+.60*vivid+.32*line-.33*paper,separating);
    dia*=mix(1.,.69+.14*vivid-.036*paper,separating);
    dye=pigmentColor;
    float resting=smoothstep(.82,1.,progress)*textureKeep*(1.-suspended);
    float headroom=clamp(p.frame.x/942.,.8,2.04);
    float strokeWeight=(.096+.79*intensity+.34*vivid)*(.85+.35*facing);
    if(later>0.) {
        float crest=sin(pass*3.14159265);
        float strokeAlpha=.40+.84*crest+.14*foldDensity;
        mass=mix(mass,strokeWeight*strokeAlpha,suspended);
        dia=mix(dia,(1.38+1.15*intensity+.66*vivid+.46*crest)*headroom,suspended);
        // A little edge colour in flight only; final pressure restores the
        // exact sampled pixel even for charcoal and the ivory backing.
        float3 trailInk=mix(float3(a.tint.rgb),pigment,.58+.36*pass);
        dye=mix(dye,trailInk,.72*suspended);
    }
    mass*=1.-.041*resting;
    dia*=1.-.034*resting;
    PowderPoint o;
    o.position=float4(clip*float2(2.,-2.)+float2(-1.,1.),0.,1.);
    float2 derivative=(a.home-a.guide)*lock+(a.guide-source)*left
                     +2.*(left-lock)*(transverse*(.43+.37*z)+v.xy*.084);
    derivative*=p.frame.xy;
    float speed=length(derivative);
    o.direction=derivative/max(.0001,speed);
    if(bridge<.5 && length(curlVelocity)>.001) o.direction=normalize(curlVelocity);
    o.stretch=1.+min(1.78,speed*.0057)*arc*(1.-focus);
    o.stretch+=(.29+.79*exp(-4.*flight))*depart*(1.-bridge)*(1.-focus);
    if(suspended>.001) {
        float2 landing=a.home-waiting;
        float len=length(landing);
        if(len>.0001)o.direction=landing/len;
        o.stretch+=.7*sin(pass*3.141593)*suspended;
    }
    o.aloft=suspended;
    o.diameter=dia*o.stretch;
    o.ink=half4(half3(dye*mass),half(mass));
    o.focus=max(focus,1.-smoothstep(.02,.46,flight))*(1.-suspended);
    return o;
}
struct PigmentPass {
    half4 settled [[color(0)]];
    half4 aloft [[color(1)]];
};
fragment PigmentPass paintGrain(PowderPoint p [[stage_in]],float2 point [[point_coord]]) {
    float2 delta=point-.5;
    float r=dot(delta,delta);
    float axial=dot(delta,p.direction);
    float cross2=max(0.,r-axial*axial);
    float motion=axial*axial+cross2*p.stretch*p.stretch;
    float w=mix((exp(-motion*25.)+.17*exp(-motion*8.4))/sqrt(p.stretch),exp(-r*26.),p.focus);
    half4 premul=p.ink*half(w);
    PigmentPass result;
    result.settled=premul*half(1.-p.aloft);
    result.aloft=premul*half(p.aloft);
    return result;
}

inline float3 carried(float4 value) {
    return value.a>.0001 ? saturate(value.rgb/value.a):float3(.9725,.957,.910);
}

// A dark, lightly mottled ground remains visible where no grain has arrived.
// It never shows the sharp native UI through a hole in the painting.
inline float3 ground(float2 uv,float t,float grain,texture3d<half> lut) {
    float3 a=noise3(lut,float3(uv*13.4,2.1+.085*t));
    float3 b=noise3(lut,float3(uv*49.+a.xy*1.33,4.+.11*t));
    float d=dot(a,float3(.33,.54,.30))+.31*b.x+.095*(grain-.5);
    float3 chalk=mix(float3(.754,.754,.848),float3(.996,.946,.841),
                     saturate(.49+d+.13*sin(6.4*uv.x+3.7*uv.y)));
    float warmth=smoothstep(-.13,.24,a.x+b.y);
    chalk=mix(chalk,float3(.983,.935,.854),.30*warmth);
    return chalk+.062*(grain-.5);
}
inline float4 develop(float4 ink,float4 loose,float3 cloud,float delta,float2 uv,
                      constant Params &p,float grain,texture3d<half> lut) {
    float t=p.time.w;
    float mass=ink.w;
    float3 dye=carried(ink);
    float3 raw=carried(loose);
    float settle=smoothstep(-.288,.031,delta);
    float arriving=smoothstep(-.69,-.16,delta);
    float wet=1.-smoothstep(p.coda.x+.62,p.coda.y+.146,t);
    float3 backing=mix(cloud,cloud*.55+float3(.043,.035,.098),arriving);
    float3 pad=ground(uv,t,grain,lut);
    backing=mix(backing,pad,smoothstep(-.29,.007,delta));
    float paint=1.-exp(-mass*(1.74+arriving*1.42));
    float3 drops=mix(dye*1.065+float3(.023,.018,.011),dye,smoothstep(-.36,-.031,delta));
    float3 arrivingInk=mix(backing,drops,saturate(paint*(.60+.40*arriving)));
    // Changing the spacing and the mass keeps the entire partially drawn
    // UI granular until the last group of particles has settled.
    float density=smoothstep(.007,.188,mass);
    float toothColour=.970+.031*density+.012*(grain-.5);
    float3 textured=mix(pad,dye*toothColour,
                        .13*density+.87*smoothstep(.0009,.036,mass));
    float3 plate=mix(arrivingInk,mix(dye,textured,wet),settle);
    float3 flightInk=mix(raw,saturate(raw*1.085),.5);
    float cover=1.-exp(-loose.w*2.36);
    float3 rgb=mix(plate,flightInk,cover);
    float start=p.coda.z+(.036*uv.y+.015*(1.-luma(dye)));
    float u=saturate((t-start)/(p.coda.w-start));
    float opacity=1.-u*u*u*(10.+u*(-15.+6.*u));
    return float4(saturate(rgb)*opacity,opacity);
}

kernel void project(texture3d<half> lut [[texture(1)]],
                    texture2d<half,access::write> target [[texture(3)]],
                    texture2d<half,access::read> powder [[texture(4)]],
                    texture2d<half,access::read> aloft [[texture(5)]],
                    constant Params &params [[buffer(0)]],uint2 gid [[thread_position_in_grid]]) {
    float2 pix=float2(gid)+.5-params.view.zw;
    float2 uv=pix/params.frame.xy;
    float t=params.time.w;
    float delay=t-settleTime(uv);
    float4 ink=params.grid.z>0. ? float4(powder.read(gid)):float4(0.);
    float4 loose=params.grid.z>0. ? float4(aloft.read(gid)):float4(0.);
    bool inside=all(uv>=0.) && all(uv<=1.);
    if(params.grid.w>0.) {
        target.write(inside ? half4(half3(carried(ink)),1.h):half4(0.),gid);return;
    }
    float grit=rand01(gid.x+17321u*gid.y);
    if(delay>.043) {
        float4 resolved=develop(ink,loose,float3(0.),delay,uv,params,grit,lut);
        target.write(inside ? half4(resolved):half4(0.),gid);
        return;
    }
    float2 q=uv-.5;
    float2 origin=params.cloud.xy/params.frame.xy;
    float2 gust=float2(.5,.415)-origin;
    float2 direction=length(gust)>.112 ? normalize(gust):normalize(float2(.96,-.24));
    float along=dot(q,direction);
    float distance=dot(q,float2(-direction.y,direction.x));
    float windDelay=.47*along+.077*sin(11.*distance-2.3*along);
    float close=smoothstep(1.93,2.58,t);
    float2 halfSize=params.frame.xy*.5;
    float dist=roundedBox(pix-halfSize,halfSize,12.);
    float rim=1.-smoothstep(-1.,.5,dist);
    float margin=mix(1.,feather(pix,params),smoothstep(.1,.8,t)*(1.-close));
    float frame=mix(1.,rim,close);
    float4 total=ink+loose;
    float opacity=1.-exp(-max(0.,total.a)*(1.84+.95*smoothstep(1.,2.1,t)));
    float3 dye=total.a>.0001 ? saturate(total.rgb/total.a):float3(0.);
    // A matte indigo substrate lies behind the loose powder. Everything
    // coloured above it comes exclusively from the accumulated splats.
    float3 sky=mix(float3(.048,.059,.129),float3(.091,.10,.217),
                   saturate(.42-.37*q.y-.27*q.x));
    float wake=smoothstep(1.13+windDelay,2.44+.24*windDelay,t);
    float neutral=mix(wake,1.,close);
    float coverage=opacity+(1.-opacity)*neutral;
    float3 body=dye*opacity+sky*(1.-opacity)*neutral;
    float4 base=float4(body,coverage)*margin*frame;
    if(delay>-.98 && inside) {
        // The upper rows set first. The lower grains remain free to roll.
        float3 bed=mix(sky,body,.58*(1.-smoothstep(-.69,-.181,delay)));
        float4 paint=develop(ink,loose,bed,delay,uv,params,grit,lut);
        float into=smoothstep(-.98,-.614,delay);
        base=mix(base,paint,into);
    }
    target.write(half4(base),gid);
}
"""

private struct FlowParams {
    var time, coda, frame, view, grid, cloud: SIMD4<Float>
}
private enum FlowError: Error { case metalUnavailable, invalidFrame, encoder, rendering, readback }

// One instance per opening. The worker owns all mutable Metal state.
// Both snapshot export and the live display use the very same projection.
final class NebulaEngine {
    private let device: MTLDevice, queue: MTLCommandQueue
    private let scatter, seed, transport, project: MTLComputePipelineState
    private let deposit: MTLRenderPipelineState
    private let mill: MTLComputePipelineState
    private var material,accumulation,drifting,delayMap:MTLTexture?
    private(set) var heldCells=0
    private(set) var firstPassFraction=0.0
    private var bank:MTLBuffer?
    private var columns=0, rows=0
    private(set) var pigmentCount=0
    private(set) var allocatedMB=0.0
    private(set) var grainMB=0.0
    #if DAWN_PROFILING
    private(set) var activeGPU=[Double]()
    #endif
    @MainActor func liveSource(_ host:NSView,ignoring overlay:NSView)->LivePigment? {
        LivePigment(host:host,ignoring:overlay,device:device,queue:queue)
    }
    private var formed=false
    // Only the exporter and tests enable this diagnostic.
    var grainAudit=false
    private let lut, badge: MTLTexture
    private var front, back: MTLTexture
    private var canvas: MTLTexture?
    private var previous = -1.0
    private(set) var gpuMilliseconds = 0.0
    private(set) var lastSize = CGSize.zero
    private var slow = 0
    private(set) var resolution: CGFloat = 1
    private let adaptive: Bool
    // Immutable layout values only. No NSView crosses to the rendering queue.
    func bind(_ parts:[DawnArrival], canvas image:CGImage?=nil,figure:CGRect?=nil,seed:UInt64?=nil) {
        guard let image=image else{return}
        let aspect=Double(image.width)/Double(image.height)
        // One stratified base sample per cell plus 25% edge samples. Even
        // ultrawide windows stay below 210,000 samples.
        columns=min(1024,max(96,Int(sqrt(164000*aspect))))
        rows=max(1,min(1024,164000/columns))
        pigmentCount=columns*rows*5/4
        let plan=ReturnPlan(width:columns,height:rows,parts:parts,figure:figure,seed:seed ?? UInt64.random(in:1...UInt64.max))
        heldCells=plan.lateCells
        firstPassFraction=1.0-Double(plan.lateCells)/Double(columns*rows)
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:columns,height:rows,mipmapped:false)
        d.storageMode = .shared
        d.usage = .shaderRead
        delayMap=device.makeTexture(descriptor:d)
        plan.bytes.withUnsafeBytes { raw in
            if let address=raw.baseAddress {
                delayMap?.replace(region:MTLRegionMake2D(0,0,columns,rows),mipmapLevel:0,withBytes:address,bytesPerRow:columns*4)
            }
        }
        material=atlas(image)
        bank=device.makeBuffer(length:pigmentCount*64,options:.storageModePrivate)
        formed=false
    }
    // Rendered entirely in the process. The image never leaves memory.
    // A real UI texel supplies the final colour of each region of the field.
    private func atlas(_ image:CGImage)->MTLTexture? {
        let w=image.width,h=image.height
        guard w>0,h>0,w<=4096,h<=4096 else{return nil}
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:w,height:h,mipmapped:false)
        d.storageMode = .shared
        d.usage = .shaderRead
        guard let page=device.makeTexture(descriptor:d),
              let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                space:space,bitmapInfo:info.rawValue),let data=ctx.data else{return nil}
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        page.replace(region:MTLRegionMake2D(0,0,w,h),mipmapLevel:0,withBytes:data,bytesPerRow:w*4)
        return page
    }
    private let space = CGColorSpace(name:CGColorSpace.sRGB)!
    private let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue |
                                              CGImageAlphaInfo.premultipliedLast.rawValue)
    init(icon:CGImage? = nil, adaptive: Bool = false) throws {
        self.adaptive = adaptive
        guard let device = MTLCreateSystemDefaultDevice(), let queue=device.makeCommandQueue()
            else { throw FlowError.metalUnavailable }
        self.device=device; self.queue=queue
        let library = try device.makeLibrary(source:nebulaSource,options:nil)
        func compute(_ name:String) throws -> MTLComputePipelineState {
            guard let f=library.makeFunction(name:name) else {throw FlowError.metalUnavailable}
            return try device.makeComputePipelineState(function:f)
        }
        scatter=try compute("scatter"); seed=try compute("seed")
        transport=try compute("transport"); project=try compute("project")
        let desc = MTLRenderPipelineDescriptor()
        let blend=desc.colorAttachments[0]!
        blend.isBlendingEnabled=true
        blend.sourceRGBBlendFactor = .one
        blend.sourceAlphaBlendFactor = .one
        mill=try compute("mill")
        desc.vertexFunction=library.makeFunction(name:"returnHome")
        desc.fragmentFunction=library.makeFunction(name:"paintGrain")
        blend.pixelFormat = .rgba16Float
        blend.destinationRGBBlendFactor = .one
        blend.destinationAlphaBlendFactor = .one
        let reserve=desc.colorAttachments[1]!
        reserve.pixelFormat = .rgba16Float
        reserve.isBlendingEnabled=true
        reserve.sourceRGBBlendFactor = .one
        reserve.sourceAlphaBlendFactor = .one
        reserve.destinationRGBBlendFactor = .one
        reserve.destinationAlphaBlendFactor = .one
        deposit=try device.makeRenderPipelineState(descriptor:desc)
        func volume(_ w:Int,_ h:Int,_ d:Int, _ format: MTLPixelFormat) throws -> MTLTexture {
            let a=MTLTextureDescriptor()
            a.textureType = .type3D
            a.pixelFormat = format
            a.width=w; a.height=h; a.depth=d
            a.usage = [.shaderRead,.shaderWrite]
            a.storageMode = .private
            guard let tx=device.makeTexture(descriptor:a) else {throw FlowError.metalUnavailable}
            return tx
        }
        front=try volume(128,112,72,.rgba16Float)
        back=try volume(128,112,72,.rgba16Float)
        lut=try volume(64,64,64,.rgba8Unorm)
        let side=512
        let b=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:side,height:side,mipmapped:false)
        b.storageMode = .shared
        b.usage = .shaderRead
        guard let badge=device.makeTexture(descriptor:b),
            let cg=icon ?? Pigment(side).render().cgImage,
            let c=CGContext(data:nil,width:side,height:side,bitsPerComponent:8,
                            bytesPerRow:side*4,space:space,bitmapInfo:info.rawValue),
            let data=c.data else {throw FlowError.metalUnavailable}
        self.badge=badge
        c.draw(cg,in:CGRect(x:0,y:0,width:side,height:side))
        badge.replace(region:MTLRegionMake2D(0,0,side,side),mipmapLevel:0,withBytes:data,bytesPerRow:4*side)
    }

    // Immutable footprint in panel pixels. The gust operates on each
    // grain individually. No animation of this rectangle or the camera.
    static func projection(_ seconds:Double, width:Double, height:Double,
                           offset:CGPoint, start:Double) -> SIMD4<Float> {
        let r=Float(width*start*0.5)
        return SIMD4(Float(width*(0.5+offset.x)),Float(height*(0.5+offset.y)),r,r)
    }

    func snapshot(size:CGSize, time seconds:Double, offset:CGPoint, inset:CGPoint = .zero,
                  panel:CGSize? = nil, iconRatio:Double = 0.080, live:MTLTexture?=nil,
                  offlinePage:CGImage?=nil) throws -> CGImage {
        let began=CACurrentMediaTime()
        let time=Double(DawnScore.phase(seconds))
        let w=Int((size.width*resolution).rounded()),h=Int((size.height*resolution).rounded())
        guard w>0,h>0,w<=4096,h<=4096,seconds.isFinite,seconds>=0 else {throw FlowError.invalidFrame}
        if canvas?.width != w || canvas?.height != h {
            let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:w,height:h,mipmapped:false)
            td.storageMode = .shared
            td.usage=[.shaderWrite,.renderTarget]
            canvas=device.makeTexture(descriptor:td)
            let dd=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:w,height:h,mipmapped:false)
            dd.storageMode = .private
            dd.usage=[.renderTarget,.shaderRead]
            accumulation=device.makeTexture(descriptor:dd)
            drifting=device.makeTexture(descriptor:dd)
        }
        let viewport=panel ?? size
        let width=viewport.width*CGFloat(w)/size.width, height=viewport.height*CGFloat(h)/size.height
        let x=inset.x*CGFloat(w)/size.width, y=inset.y*CGFloat(h)/size.height
        guard let output=canvas,let accum=accumulation,let loose=drifting,let map=delayMap,let cmd=queue.makeCommandBuffer(),
              let e=cmd.makeComputeCommandEncoder() else {throw FlowError.encoder}
        let latest=live ?? offlinePage.flatMap{atlas($0)}
        let amount=latest == nil ? 0:min(1.0,max(0,(seconds-2.20)/0.47))
        let fraction=Float(amount*amount*(3-2*amount))*(live == nil ? 1 : -1)
        let bytes=MemoryLayout<FlowParams>.stride
        var p=FlowParams(time:SIMD4(Float(time),0,fraction,Float(seconds)),
                         coda:DawnScore.coda,
                         frame:SIMD4(Float(width),Float(height),Float(offset.x),Float(offset.y)),
                         view:SIMD4(Float(w),Float(h),Float(x),Float(y)),
                         grid:SIMD4(Float(columns),Float(rows),0,grainAudit ? 1:0),
                         cloud:Self.projection(seconds,width:width,height:height,offset:offset,start:iconRatio))
        func run(_ pipe:MTLComputePipelineState,_ tex:[MTLTexture],_ grid:MTLSize,_ group:MTLSize) {
            e.setComputePipelineState(pipe)
            for (i,t) in tex.enumerated(){ e.setTexture(t,index:i) }
            e.setBytes(&p,length:bytes,index:0)
            e.dispatchThreads(grid,threadsPerThreadgroup:group)
        }
        let all=MTLSize(width:front.width,height:front.height,depth:front.depth)
        let cube=MTLSize(width:8,height:4,depth:4)
        if previous<0 || time<previous {
            run(scatter,[lut],MTLSize(width:64,height:64,depth:64),cube)
            run(seed,[front,lut],all,cube)
            previous=0
        }
        if !formed,let page=material,let buffer=bank {
            e.setBuffer(buffer,offset:0,index:1)
            run(mill,[page,lut,badge],MTLSize(width:pigmentCount,height:1,depth:1),MTLSize(width:128,height:1,depth:1))
            formed=true
        }
        if pigmentCount>0 && !formed {throw FlowError.metalUnavailable}
        let delta=seconds>4.48 ? 0:time-previous
        if delta>0 {
            let count=min(4,max(1,Int(ceil(delta/0.022))))
            let step=delta/Double(count)
            for i in 1...count {
                p.time.x=Float(previous+step*Double(i))
                p.time.y=Float(min(0.045,step))
                run(transport,[front,back],all,cube)
                swap(&front,&back)
            }
        }
        previous=time
        e.endEncoding()
        if formed,let buffer=bank {
            p.grid.z=1
            let rp=MTLRenderPassDescriptor()
            let dest=rp.colorAttachments[0]!
            dest.texture=accum
            dest.loadAction = .clear
            dest.clearColor=MTLClearColorMake(0,0,0,0)
            dest.storeAction = .store
            let residual=rp.colorAttachments[1]!
            residual.texture=loose
            residual.loadAction = .clear
            residual.clearColor=MTLClearColorMake(0,0,0,0)
            residual.storeAction = .store
            guard let paint=cmd.makeRenderCommandEncoder(descriptor:rp) else{throw FlowError.encoder}
            paint.setRenderPipelineState(deposit)
            paint.setVertexBytes(&p,length:bytes,index:0)
            paint.setVertexBuffer(buffer,offset:0,index:1)
            paint.setVertexTexture(front,index:0)
            paint.setVertexTexture(map,index:1)
            paint.setVertexTexture(latest ?? badge,index:2)
            paint.drawPrimitives(type:.point,vertexStart:0,vertexCount:pigmentCount)
            paint.endEncoding()
        }
        guard let projection=cmd.makeComputeCommandEncoder() else{throw FlowError.encoder}
        projection.setComputePipelineState(project)
        projection.setBytes(&p,length:bytes,index:0)
        projection.setTexture(lut,index:1)
        projection.setTexture(output,index:3)
        projection.setTexture(accum,index:4)
        projection.setTexture(loose,index:5)
        projection.dispatchThreads(MTLSize(width:w,height:h,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:8,depth:1))
        projection.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else {throw cmd.error ?? FlowError.rendering}
        // Sample the resident Metal resources before releasing the source image.
        allocatedMB=max(allocatedMB,Double(device.currentAllocatedSize)/1048576)
        if formed {material=nil}
        grainMB=Double((bank?.allocatedSize ?? 0)+accum.allocatedSize+loose.allocatedSize+map.allocatedSize)/1048576
        gpuMilliseconds=max(0,cmd.gpuEndTime-cmd.gpuStartTime)*1000
        #if DAWN_PROFILING
        if seconds>=1.78 {activeGPU.append(gpuMilliseconds)}
        #endif
        lastSize=CGSize(width:w,height:h)
        // A single completed surface is copied to immutable storage. AppKit
        // may hold the previous frame while the worker reuses this texture.
        guard let raw=NSMutableData(length:w*h*4) else {throw FlowError.readback}
        output.getBytes(raw.mutableBytes,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
        guard let provider=CGDataProvider(data:raw as CFData),
              let frame=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,
                        space:space,bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:true,
                        intent:.defaultIntent) else {throw FlowError.readback}
        if adaptive && time>0.06 {
            slow=(gpuMilliseconds>10.5 || CACurrentMediaTime()-began>0.015) ? slow+1:max(0,slow-1)
            if slow>=3 {
                resolution=max(0.62,resolution*0.82)
                slow=0
            }
        }
        return frame
    }
}

import Foundation

// The mark is in final page coordinates. It belongs to the individual grain
// at that location, not to a hole cut in a previously finished picture.
struct ReturnPlan {
    let width:Int
    let height:Int
    let bytes:[UInt8]
    let lateCells:Int
    let patches:Int

    private struct Die {
        var state:UInt64
        mutating func next()->Double {
            state=state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 32)/4294967296
        }
        mutating func signed()->Double { 2*next()-1 }
    }

    init(width w:Int,height h:Int,parts:[DawnArrival],figure:CGRect?=nil,seed:UInt64) {
        width=w; height=h
        var rand=Die(state:seed)
        _=rand.next()
        let n=w*h
        var ranks=[UInt16](repeating:0,count:n)
        var marks=[UInt8](repeating:0,count:n*4)
        var cnt=0

        func rect(_ kind:Int,_ index:Int,_ fallback:CGRect)->CGRect {
            guard let part=parts.first(where:{$0.kind==kind && $0.index==index}),
                  part.bounds.width>0,part.bounds.height>0,!part.rect.isEmpty else {return fallback}
            let b=part.bounds,a=part.rect
            return CGRect(x:(a.minX-b.minX)/b.width,y:(a.minY-b.minY)/b.height,
                          width:a.width/b.width,height:a.height/b.height)
        }
        let sky=rect(0,0,CGRect(x:.zero,y:0.088,width:1,height:0.191))
        let route=rect(1,0,CGRect(x:0.022,y:0.355,width:0.956,height:0.47))
        let landscape=max(0.08,min(0.30,route.height*0.48))
        let tab=rect(3,0,CGRect(x:0.023,y:0.292,width:0.15,height:0.05))
        let foot=rect(5,0,CGRect(x:0.023,y:0.895,width:0.1,height:0.046))
        let ratio=Double(w)/Double(h)
        let aspect=max(0.72,min(1.35,sqrt(1.45/ratio)))
        func patch(_ x:Double,_ y:Double,_ sx:Double,_ sy:Double,_ spin:Double) {
            let a=spin+rand.signed()*0.26
            let co=cos(a),si=sin(a)
            let rx=sx*(1+0.14*rand.signed())*aspect
            let ry=sy*(1+0.15*rand.signed())/aspect
            let cx=min(1.001,max(-0.001,x)),cy=min(1.001,max(-0.001,y))
            let dx=1.64*(abs(co)*rx+abs(si)*ry/ratio)
            let dy=1.64*(abs(si)*rx*ratio+abs(co)*ry)
            let x0=max(0,Int((cx-dx)*Double(w))), x1=min(w,Int((cx+dx)*Double(w))+1)
            let y0=max(0,Int((cy-dy)*Double(h))), y1=min(h,Int((cy+dy)*Double(h))+1)
            if x0>=x1 || y0>=y1 {return}
            let phase=rand.next()*6.28, ripple=rand.next()*6.28
            let tag=UInt8(1+Int(253*rand.next()))
            let mx=UInt8(clamping:Int((cx*255).rounded())),my=UInt8(clamping:Int((cy*255).rounded()))
            cnt+=1
            for row in y0..<y1 {
                let py=(Double(row)+0.5)/Double(h)-cy
                for col in x0..<x1 {
                    let px=(Double(col)+0.5)/Double(w)-cx
                    let u=(co*px+si*py/ratio)/rx
                    let v=(co*py-si*px*ratio)/ry
                    let r2=u*u+v*v
                    if r2>2.7 {continue}
                    // Brush scallops at three scales. Only the edge is porous.
                    let warp=0.145*sin(4.0*u+2.1*v+phase)+0.103*cos(5.1*v-2.0*u+ripple)
                    let grit=0.107*sin(10*u+7.5*v+ripple)+0.079*cos(18*v-7*u+phase)
                    let field=1.56-sqrt(r2)+warp+grit+0.291*rand.signed()+0.090*sin(33*v+phase+2.4*u)
                    let score=UInt16(clamping:Int(max(0,field)*2048))
                    let j=row*w+col
                    if score>ranks[j] {
                        ranks[j]=score
                        marks[4*j+1]=mx; marks[4*j+2]=my; marks[4*j+3]=tag
                    }
                }
            }
        }
        // Span the real border, colour-rich artwork, chart and tools.
        // Layout is read once, so compact and tall panels use the same rule.
        let right=rand.next()>0.5
        patch(right ? 0.988:0.012,0.029+0.021*rand.next(),0.067,0.09,right ? -0.41:0.41)
        patch(sky.minX+sky.width*(0.19+0.15*rand.next()),sky.maxY-0.010,0.086,0.041,-0.22)
        patch(sky.minX+sky.width*(0.814+0.11*rand.next()),sky.midY+0.018*rand.signed(),0.055,0.030,0.18)
        patch(sky.minX+sky.width*(0.42+0.08*rand.next()),sky.minY+0.005,0.059,0.032,-0.38)
        patch(0.16+rand.next()*0.68,tab.midY,0.048,0.023,-0.06)
        let flip=rand.next()>0.5
        patch(flip ? 0.043:0.950,route.minY+landscape*(0.30+rand.next()*0.43),0.097,0.055,flip ? -0.52:0.52)
        patch(0.47+0.108*rand.signed(),route.minY+landscape*0.57,0.063,0.036,0.30)
        patch(flip ? 0.83:0.205,route.minY+landscape*0.97,0.073,0.031,-0.28)
        patch(0.30+0.24*rand.next(),route.minY+route.height*0.70,0.083,0.033,-0.26)
        patch(flip ? 0.98:0.012,route.maxY-0.072,0.084,0.071,-0.55)
        patch(0.67+0.12*rand.next(),route.maxY-0.004,0.059,0.032,-0.21)
        patch(0.13+0.21*rand.next(),foot.midY,0.063,0.030,-0.17)
        patch(right ? 0.055:0.954,0.971,0.085,0.063,0.33)
        patch(0.036,sky.midY+0.011,0.036,0.040,-0.57)
        patch(0.976,sky.maxY-0.012,0.049,0.028,0.42)
        patch(0.72+0.15*rand.signed(),route.minY+0.006,0.066,0.023,0.14)
        patch(0.11+0.08*rand.next(),route.maxY-0.045,0.079,0.026,-0.17)
        patch(0.32+0.42*rand.next(),0.990,0.075,0.033,0.12)
        if let keep=figure,let bounds=parts.first?.bounds,bounds.width>0,bounds.height>0 {
            // No second-pass cut across the small face. Reallocate that
            // area to surrounding edges without reducing the reserved quota.
            let x0=max(0,Int(floor((keep.minX-bounds.minX)*Double(w)/bounds.width)))
            let y0=max(0,Int(floor((keep.minY-bounds.minY)*Double(h)/bounds.height)))
            let x1=min(w,Int(ceil((keep.maxX-bounds.minX)*Double(w)/bounds.width)))
            let y1=min(h,Int(ceil((keep.maxY-bounds.minY)*Double(h)/bounds.height)))
            if x1>x0 && y1>y0 {for y in y0..<y1 {for x in x0..<x1 {ranks[y*w+x]=0}}}
        }
        // Quantile selection keeps the same area even when patches overlap.
        var bins=[Int](repeating:0,count:8192)
        for score in ranks {bins[Int(score)]+=1}
        let wanted=min(n/10,n-bins[0])
        var remaining=wanted, cutoff=8191
        while cutoff>0 && remaining>bins[cutoff] {
            remaining-=bins[cutoff]
            cutoff-=1
        }
        var selected=0
        for j in 0..<n {
            let value=Int(ranks[j])
            if value>cutoff || (value==cutoff && remaining>0) {
                if value==cutoff {remaining-=1}
                let depth=Double(value-cutoff)/2150
                marks[4*j]=UInt8(clamping:1+Int(depth*254))
                selected+=1
            } else {
                marks[4*j]=0
            }
        }
        patches=cnt;lateCells=selected;bytes=marks
    }
}

import AppKit
import Metal
import QuartzCore

// An independent rendering tree. It borrows the artwork of this window and
// follows its transforms, masks and paths. It never includes the wind overlay,
// reads the desktop or requests a screen/audio capture session.
@MainActor final class LivePigment {
    let texture:MTLTexture
    let renderer:CARenderer
    private let root=CALayer()
    private let rgb=CGColorSpace(name:CGColorSpace.sRGB)!
    private weak var host:NSView?
    private weak var network:NetworkView?
    private var sourceViews=[ObjectIdentifier:NSView]()
    private var ignored=Set<ObjectIdentifier>()
    private var entries=[ObjectIdentifier:Replica]()
    private var stamp=0
    private var lastSample:Double?
    private var refreshing=false
    private var lastTime=0.0
    private var revision=0
    private let outputScale:CGFloat
    private final class Replica {
        weak var model:CALayer?
        let copy:CALayer
        var tile:CGImage?
        var drawn=0
        var seen=0
        var native=true
        var kind=0
        init(_ src:CALayer) {
            model=src
            if src is CAShapeLayer {copy=CAShapeLayer();kind=1}
            else if src is CAGradientLayer {copy=CAGradientLayer();kind=2}
            else {copy=CALayer()}
        }
    }

    init?(host v:NSView, ignoring overlay:NSView, device:MTLDevice, queue:MTLCommandQueue) {
        guard v.bounds.width>0,v.bounds.height>0 else{return nil}
        host=v
        let s=min(1.34,1580/max(v.bounds.width,v.bounds.height),
                  sqrt(1_370_000/(v.bounds.width*v.bounds.height)))
        let w=max(1,Int((v.bounds.width*s).rounded())), h=max(1,Int((v.bounds.height*s).rounded()))
        outputScale=s
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.storageMode = .private
        desc.usage=[.renderTarget,.shaderRead,.shaderWrite]
        guard let tex=device.makeTexture(descriptor:desc) else{return nil}
        texture=tex
        renderer=CARenderer(mtlTexture:tex,options:[kCARendererColorSpace:rgb,kCARendererMetalCommandQueue:queue])
        if let layer=overlay.layer {ignored.insert(ObjectIdentifier(layer))}
        collect(v)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame=CGRect(x:0,y:0,width:w,height:h)
        root.backgroundColor=NSColor(srgbRed:248/255,green:244/255,blue:232/255,alpha:1).cgColor
        renderer.layer=root
        renderer.bounds=root.bounds
        CATransaction.commit()
    }
    private func collect(_ view:NSView) {
        if let l=view.layer {sourceViews[ObjectIdentifier(l)]=view}
        if let n=view as? NetworkView {network=n}
        for sub in view.subviews {collect(sub)}
    }
    func invalidate() {
        renderer.layer=nil
        root.sublayers=nil
        entries.removeAll()
        sourceViews.removeAll()
        host=nil
    }
    private func paper(_ layer:CALayer,_ topDown:Bool,children:[CALayer],scale:CGFloat)->CGImage? {
        let r=layer.bounds
        let w=Int((r.width*scale).rounded()),h=Int((r.height*scale).rounded())
        guard w>0,h>0,w<=4096,h<=4096,let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
        if topDown {c.translateBy(x:0,y:CGFloat(h));c.scaleBy(x:CGFloat(w)/r.width,y:-CGFloat(h)/r.height)}
        else {c.scaleBy(x:CGFloat(w)/r.width,y:CGFloat(h)/r.height)}
        c.translateBy(x:-r.minX,y:-r.minY)
        // Encapsulated in one disabled transaction. Only cache the backing
        // of this view; moving children are independent layers on the GPU.
        let shown=children.filter{!$0.isHidden}
        for l in shown {l.isHidden=true}
        defer {for l in shown {l.isHidden=false}}
        layer.render(in:c)
        return c.makeImage()
    }
    private func replicate(_ src:CALayer,figure:Bool=false)->CALayer {
        let k=ObjectIdentifier(src)
        let entry:Replica
        if let old=entries[k],old.model === src {entry=old}
        else {entry=Replica(src);entries[k]=entry}
        let dst=entry.copy, first=entry.seen==0
        entry.seen=stamp
        let own=sourceViews[k]
        let active=(src.animationKeys() ?? []).contains{ $0 != "arrive" && $0 != "dawn" }
        let live=active ? (src.presentation() ?? src):src
        let visible=src.isHidden
        if dst.isHidden != visible {dst.isHidden=visible}
        if visible && !first {return dst}
        if first || dst.bounds != src.bounds {dst.bounds=src.bounds;entry.tile=nil}
        if first || dst.anchorPoint != src.anchorPoint {dst.anchorPoint=src.anchorPoint}
        if first || dst.position != src.position {dst.position=src.position}
        if first || dst.zPosition != src.zPosition {dst.zPosition=src.zPosition}
        if first || !CATransform3DEqualToTransform(live.transform,dst.transform) {dst.transform=live.transform}
        if first || dst.opacity != src.opacity {dst.opacity=src.opacity}
        if first {
            dst.isGeometryFlipped=src.isGeometryFlipped
            dst.sublayerTransform=src.sublayerTransform
            dst.contentsScale=src.contentsScale
            dst.contentsGravity=src.contentsGravity
            dst.contentsRect=src.contentsRect
            dst.masksToBounds=src.masksToBounds
            dst.cornerRadius=src.cornerRadius
            dst.borderWidth=src.borderWidth
            dst.borderColor=src.borderColor
            dst.backgroundColor=src.backgroundColor
        }
        let all=src.sublayers ?? []
        let children:[CALayer]
        let companion=own is PrincePlayer
        if let v=own {
            children=all.filter{sourceViews[ObjectIdentifier($0)] != nil || $0.isMember(of:CALayer.self) || companion}
            let volatile = refreshing && (v === network || (v.bounds.width>300 && network.map{v.isDescendant(of:$0)} == true))
            if (entry.tile==nil || volatile) && (src.contents != nil || children.count != all.count) {
                let rasterScale=min(2,max(1,outputScale*1.18))
                entry.tile=paper(src,v.isFlipped,children:children,scale:rasterScale)
                dst.contents=entry.tile
            }
        } else if figure {
            children=[]
            dst.contents=paper(src,true,children:[],scale:2)
        } else {
            children=all
            if let img=src.contents as AnyObject? {
                if dst.contents as AnyObject? !== img {dst.contents=img}
            } else if dst.contents != nil {dst.contents=nil}
        }
        if entry.kind==1,let a=src as? CAShapeLayer,let b=dst as? CAShapeLayer{
            b.path=a.path;b.fillColor=a.fillColor;b.strokeColor=a.strokeColor
            b.lineWidth=a.lineWidth;b.lineCap=a.lineCap;b.lineJoin=a.lineJoin
            b.strokeStart=a.strokeStart;b.strokeEnd=a.strokeEnd
        } else if entry.kind==2,let a=src as? CAGradientLayer,let b=dst as? CAGradientLayer {
            b.colors=a.colors;b.locations=a.locations;b.startPoint=a.startPoint;b.endPoint=a.endPoint
        }
        if let mask=src.mask {let next=replicate(mask); if dst.mask !== next {dst.mask=next}}
        else if dst.mask != nil {dst.mask=nil}
        if !children.isEmpty || dst.sublayers != nil {
            let next=children.compactMap { l->CALayer? in
                if ignored.contains(ObjectIdentifier(l)) {return nil}
                return replicate(l,figure:companion)
            }
            if next != (dst.sublayers ?? []) {dst.sublayers=next}
        }
        return dst
    }

    @discardableResult func paint(time:Double,at hostTime:Double)->Bool {
        guard let v=host,let src=v.layer else{return false}
        let sample=network?.openingSample
        refreshing=lastSample != sample
        if refreshing {lastSample=sample; v.window?.displayIfNeeded()}
        stamp+=1
        CATransaction.begin();CATransaction.setDisableActions(true)
        let page=replicate(src)
        if page.superlayer==nil {
            page.anchorPoint = .zero
            page.position = .zero
            let mount=CALayer()
            mount.anchorPoint = .zero
            mount.bounds=v.bounds
            mount.position = .zero
            mount.transform=CATransform3DMakeScale(root.bounds.width/v.bounds.width,root.bounds.height/v.bounds.height,1)
            root.addSublayer(mount)
            mount.addSublayer(page)
        }
        page.anchorPoint = .zero;page.position = .zero
        if stamp%15==0 {entries=entries.filter{$0.value.seen==stamp}}
        CATransaction.commit()
        CATransaction.flush()
        let now=max(lastTime+0.00001,hostTime)
        lastTime=now
        renderer.beginFrame(atTime:now,timeStamp:nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        return true
    }
}
