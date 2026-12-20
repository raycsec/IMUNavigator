import Foundation

@main struct PresentationCheck {
    static func main() {
        var policy = PresentationPolicy()
        var stage = 0, readings = 0, status = 0
        let presentation = NavigationPresentation()
        for i in 0..<2000 {
            let output = policy.due(Double(i)/200,visible:true,recording:true,limited:false)
            if output.contains(.stage) { stage += 1 }
            if output.contains(.readings) { readings += 1 }
            if output.contains(.signal) { status += 1 }
            presentation.update(output,path:true,map:false)
        }
        precondition((95...106).contains(stage) && (45...54).contains(readings) && status<=27)
        precondition(presentation.hasPath && !presentation.hasMap && presentation.stage==UInt64(stage))
        for i in 2000..<4000 {
            precondition(policy.due(Double(i)/200,visible:false,recording:true,limited:false).isEmpty)
        }
        let first = policy.due(20,visible:true,recording:true,limited:true)
        precondition(first == [.stage,.readings,.signal])
        precondition(policy.due(20.11,visible:true,recording:true,limited:true).isEmpty)
        precondition(policy.due(21.2,visible:true,recording:false,limited:false) == .signal)
        presentation.update(.signal,path:true,map:false,riding:true)
        precondition(presentation.riding && presentation.stage==UInt64(stage))
        presentation.update([],path:false,map:false,riding:false)
        precondition(presentation.riding && presentation.hasPath)
        presentation.update(.readings,path:true,map:false,riding:false)
        precondition(!presentation.riding && presentation.hasPath)
        print("PASS independent presentation clocks at 200 Hz, foreground",stage,readings,status,"hidden 0")
    }
}
