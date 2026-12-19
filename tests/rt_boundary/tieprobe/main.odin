package main
import rt "../../../odin/rt"
import "core:fmt"

Rec :: struct { n, pos: int, ids, off: [16]int }
event :: proc(user:rawptr, off:int, p:^int) {
    r := (^Rec)(user)
    assert(r.pos == off)
    r.ids[r.n], r.off[r.n] = p^, off
    r.n += 1
}
release :: proc(user:rawptr, off:int, ch,note:u8) {
    assert(ch==0 && note==60)
    p := -60
    event(user,off,&p)
}
render :: proc(user:rawptr, off,frames:int) {
    r := (^Rec)(user)
    assert(frames>0 && r.pos==off)
    r.pos+=frames
}
classify :: proc(p:^int) -> rt.Note_Action {
    if p^==1 {return {.On,0,60}}
    return {}
}
main :: proc() {
    t:rt.Transport(int)
    m:rt.Tempo_Map
    seg:[2]rt.Tempo_Segment
    tmp:[2]rt.Tempo_Change
    assert(rt.tempo_map_init_constant(&m,seg[:],tmp[:],48000,480,120)==.None)
    ev,buf,sort:[3]rt.Tick_Event(int)
    ev={{0,0,1},{2,0,2},{3,0,3}}
    cp:[4]rt.Active_Notes
    assert(rt.transport_init(&t,m,buf[:],sort[:],ev[:],cp[:],1,classify)==.None)
    r:Rec
    s:=rt.Transport_Sink(int){&r,event,release,render}
    assert(rt.transport_apply_command(&t,rt.cmd_set_loop({0,1,true}),&s))
    assert(rt.transport_apply_command(&t,rt.cmd_play(),&s))
    assert(rt.transport_process_block(&t,1,&s)==.Ok)
    assert(r.n==1 && r.ids[0]==1 && r.off[0]==0 && r.pos==1)
    r={}
    assert(rt.transport_apply_command(&t,rt.cmd_set_speed(2),&s))
    assert(rt.transport_process_block(&t,50,&s)==.Ok)
    pos:=rt.transport_current_tick(&t)*5000
    fmt.println(r.ids[:r.n],r.off[:r.n],t.loop_pass,t.pending_wrap,pos)
    assert(r.n==4 && r.pos==50 && t.loop_pass==2 && !t.pending_wrap && t.run_frames==1)
    for i in 0..<4 {
        assert(r.ids[i]==(-60 if i%2==0 else 1))
        assert(r.off[i]==(24 if i<2 else 49))
    }
    assert(pos>199.999 && pos<200.001)
}
