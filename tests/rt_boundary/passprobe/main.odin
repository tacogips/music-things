package main
import rt "../../../odin/rt"
import "core:fmt"
import "core:os"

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
    if p^==2 {return {.On,0,60}}
    return {}
}
phase :: proc(mode:int) -> int {
    t:rt.Transport(int)
    m:rt.Tempo_Map
    seg:[2]rt.Tempo_Segment
    tmp:[2]rt.Tempo_Change
    assert(rt.tempo_map_init_constant(&m,seg[:],tmp[:],48000,480,120)==.None)
    ev,buf,sort:[3]rt.Tick_Event(int)
    ev={{1,0,1},{2,0,2},{3,0,3}}
    if mode==4 { ev={{0,0,1},{10,0,2},{11,0,3}} }
    cp:[4]rt.Active_Notes
    assert(rt.transport_init(&t,m,buf[:],sort[:],ev[:],cp[:],1,classify)==.None)
    r:Rec
    s:=rt.Transport_Sink(int){&r,event,release,render}
    assert(rt.transport_apply_command(&t,rt.cmd_play(),&s))
    if mode==4 {
        assert(rt.transport_apply_command(&t,rt.cmd_set_speed(200),&s))
        assert(rt.transport_apply_command(&t,rt.cmd_set_loop({0,11,true}),&s))
        assert(rt.transport_process_block(&t,3,&s)==.Ok)
        assert(r.n==1 && r.ids[0]==1 && r.pos==3 && t.pending_wrap && t.cursor==1)
        snap:=rt.transport_snapshot(&t)
        r={}
        assert(rt.transport_process_block(&t,0,nil)==.Ok)
        assert(rt.transport_process_block(&t,0,&s)==.Ok)
        assert(rt.transport_snapshot(&t)==snap && t.pending_wrap && t.cursor==1 && t.run_frames==3 && r.n==0 && r.pos==0)
        assert(rt.transport_process_block(&t,1,&s)==.Ok)
        assert(r.pos==1 && r.n==3 && r.ids[0]==2 && r.ids[1]==-60 && r.ids[2]==1 && !t.pending_wrap && t.loop_pass==1)
        fmt.println("zero wrap OK",r.ids[:r.n],r.off[:r.n])
        return 0
    }
    assert(rt.transport_apply_command(&t,rt.cmd_set_speed(4),&s))
    assert(rt.transport_apply_command(&t,rt.cmd_set_loop({0,2,true}),&s))
    assert(rt.transport_process_block(&t,30,&s)==.Ok)
    assert(t.loop_pass==1 && t.run_frames==5)
    tr,e:=rt.speed_trainer_init(4,5,1,1)
    assert(e==.None && rt.transport_apply_command(&t,rt.cmd_set_speed_trainer(tr,true),&s))
    assert(t.loop_pass==0 && t.trainer_enabled && t.trainer==tr)
    fmt.println("after install", t.run_frames,t.anchor_seconds,t.anchor_tick)
    kept:=t.run_frames==5 && t.anchor_seconds==0 && t.anchor_tick==0
    r={}
    assert(rt.transport_process_block(&t,21,&s)==.Ok)
    fmt.println("event",r.off[0],"pass",t.loop_pass,"speed",t.speed)
    assert(t.loop_pass==1 && t.speed==5)
    if !kept || r.off[0]!=8 {return 1}
    return 0
}
main :: proc() {os.exit(phase(0))}
