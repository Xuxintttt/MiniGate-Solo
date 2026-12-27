// swiftc -parse-as-library mac/{Theme,NetworkView,Pulse,StringMeter,MusicMeter,PlayerAudio,MusicControl,RouteConcert,Prince}.swift tests/network_view.swift -o /tmp/traffic-test
import Foundation

@main
struct TrafficTest {
    typealias Counter = InterfaceTraffic.Counter
    static func main() {
        var chart = InterfaceTraffic()
        let start = ["en0": Counter(received: 100, sent: 20), "en1": Counter(received: 200, sent: 40)]
        let next = ["en1": Counter(received: 250, sent: 80), "en0": Counter(received: 300, sent: 30)]
        chart.record(start, at: 0, wall: 0)
        precondition(chart.samples.isEmpty)
        chart.record(next, at: 0.1, wall: 0.1)
        precondition(chart.samples.isEmpty)
        chart.record(next, at: 1.25, wall: 1.25)
        precondition(chart.samples.count == 1 && chart.samples[0].down == 200 && chart.samples[0].up == 40)
        chart.record(next, at: 2.25, wall: 2.25)
        precondition(chart.samples.last?.down == 0 && chart.samples.last?.up == 0)
        chart.record(start, at: 3.25, wall: 3.25)
        precondition(chart.samples.isEmpty)
        let one = ["en0": Counter(received: 401, sent: 100)]
        chart.record(one, at: 4, wall: 4)
        precondition(chart.samples.isEmpty)
        chart.record(one, at: 5, wall: 5)
        chart.record(one, at: 6, wall: 101)
        precondition(chart.samples.isEmpty)
        chart.record(one, at: 7, wall: 102)
        chart.record(one, at: 13, wall: 108)
        precondition(chart.samples.isEmpty)
        for second in 14...98 {
            chart.record(one, at: Double(second), wall: Double(second + 95))
        }
        precondition(chart.samples.count == 60 && chart.samples.first?.start == 38)
        chart.record([:], at: 99, wall: 194)
        precondition(chart.samples.isEmpty && chart.counters.isEmpty)
        precondition(InterfaceTraffic.rate(nil) == ("—", ""))
        precondition(InterfaceTraffic.rate(0) == ("0", "B/s"))
        precondition(InterfaceTraffic.rate(0.4) == ("0.40", "B/s"))
        precondition(InterfaceTraffic.rate(1_250) == ("1.25", "kB/s"))
        precondition(InterfaceTraffic.rate(5_000_000) == ("5.00", "MB/s"))
        precondition(TrafficWave.span == 60)
        let series = [
            InterfaceTraffic.Sample(start:0,end:1,down:0,up:20),
            InterfaceTraffic.Sample(start:1,end:2.25,down:1_000,up:0),
            InterfaceTraffic.Sample(start:2.25,end:3,down:12,up:500)
        ]
        for p in series {
            precondition(TrafficWave.level(series,at:p.end,down:true) == p.down)
            precondition(TrafficWave.level(series,at:p.end,down:false) == p.up)
        }
        let halfway = TrafficWave.level(series,at:1.625,down:true)
        precondition(abs(halfway-500) < 1e-9)
        let quarter = TrafficWave.mix(0,1,0.25)
        precondition(abs(quarter-0.1464466094067262) < 1e-12)
        for (a,b) in [(0.0,1e9),(33.0,33.0),(1e9,0.0)] {
            var prev = a
            for i in 0...1000 {
                let y = TrafficWave.mix(a,b,Double(i)/1000)
                precondition(y >= min(a,b) && y <= max(a,b))
                precondition(b >= a ? y >= prev : y <= prev)
                prev = y
            }
        }
        let top = TrafficWave.range(series,previous:2)
        precondition(top >= 1_000 && TrafficWave.range(series,previous:top) == top)
        let afterPeak = TrafficWave.range([series[0]],previous:top)
        precondition(afterPeak < top && afterPeak >= top/2)
        print("NetworkView sampling tests passed")
    }
}
