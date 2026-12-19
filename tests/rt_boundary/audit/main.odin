package main
import rt "../../../odin/rt"
import "core:fmt"
import "core:os"

Rec :: struct { n, pos: int, ids, off: [16]int }
count_drain :: proc(user: rawptr, item: ^int) {
    count := (^int)(user)
    count^ += 1
}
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
    if mode==0 {
        assert(rt.transport_process_block(&t,14,&s)==.Ok)
        assert(r.n==1 && r.pos==14)
        return r.off[0]
    }
    assert(rt.transport_process_block(&t,5,&s)==.Ok)
    assert(r.n==0 && r.pos==5)
    r={}
    assert(rt.transport_process_block(&t,0,&s)==.Ok)
    if mode==2 { assert(rt.transport_apply_command(&t,rt.cmd_set_speed(4),&s)) }
    if mode==3 {
        tr,e:=rt.speed_trainer_init(4,5,1,1)
        assert(e==.None && rt.transport_apply_command(&t,rt.cmd_set_speed_trainer(tr,true),&s))
    }
    assert(rt.transport_process_block(&t,9,&s)==.Ok)
    assert(r.n==1 && r.pos==9)
    return 5+r.off[0]
}
main :: proc() {
    ring:rt.Ring(int)
    slots:[4]int
    assert(rt.ring_init_at(&ring,slots[:],4,max(u64)-1)==.None)
    p,c:=rt.ring_producer(&ring),rt.ring_consumer(&ring)
    input:=[5]int{10,11,12,13,14}
    assert(rt.producer_push_slice(p,input[:])==4 && !rt.producer_try_push(p,14))
    assert(rt.producer_push_slice(p,input[:0])==0)
    assert(rt.consumer_drain(c,0,nil,nil)==0 && rt.consumer_len(c)==4)
    visited := 0
    assert(rt.consumer_drain(c,0,&visited,count_drain)==0 && visited==0 && rt.consumer_len(c)==4)
    dst:=[5]int{-1,-1,-1,-1,-1}
    assert(rt.consumer_pop_slice(c,dst[:0])==0 && rt.consumer_len(c)==4)
    assert(rt.consumer_pop_slice(c,dst[:])==4 && dst==[5]int{10,11,12,13,-1})
    w,rd:=rt.ring_inspect_counters(&ring)
    assert(w==2 && rd==2)
    fmt.println("ring OK",w,rd,dst)
    sched:rt.Sample_Scheduler(int)
    ev,buf,sort:[3]rt.Timed_Event(int)
    ev={{3,1,30},{3,0,10},{3,0,20}}
    assert(rt.scheduler_init(&sched,buf[:],sort[:],ev[:])==.None)
    r:Rec
    s:=rt.Event_Sink(int){&r,event,render}
    assert(rt.scheduler_process_block(&sched,3,&s)==.Ok && r.pos==3 && r.n==0)
    r={}
    assert(rt.scheduler_process_block(&sched,0,nil)==.Ok && rt.scheduler_process_block(&sched,0,&s)==.Ok)
    assert(r.n==0 && r.pos==0 && sched.cursor==0 && sched.playhead==3)
    assert(rt.scheduler_process_block(&sched,1,&s)==.Ok && r.pos==1 && r.n==3 && r.ids[0]==10 && r.ids[1]==20 && r.ids[2]==30)
    fmt.println("scheduler OK",r.ids[:r.n],r.off[:r.n])
    _=phase(4)
    bad:=false
    for i in 0..<4 {
        actual:=phase(i)
        fmt.println("phase mode",i,"expected 13 actual",actual)
        if actual!=13 {bad=true}
    }
    if bad {os.exit(1)}
}
