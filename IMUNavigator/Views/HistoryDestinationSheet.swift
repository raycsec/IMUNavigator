import SwiftUI

/// Index all recorded samples without creating a map annotation or a view for
/// each point. The choice is a destination only, never a current location.
struct HistoryDestinationSheet: View {
    let samples: PersonalRouteSamples
    let hasMap: Bool
    let choose: (Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ordinal: Int
    @State private var preview:PersonalRouteGoal.Sample?
    @State private var previewOrdinal=0
    @State private var number: String
    init(samples:PersonalRouteSamples,selected:Int?,hasMap:Bool,choose:@escaping (Int?) -> Void) {
        self.samples=samples; self.hasMap=hasMap; self.choose=choose
        let n = min(max(1,(selected ?? 0)+1),max(1,samples.count))
        _ordinal=State(initialValue:n); _number=State(initialValue:String(n))
    }
    private var valid:Bool { number == String(ordinal) && samples.indices.contains(ordinal-1) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Button { step(-1) } label:{ Image(systemName:"chevron.left") }
                            .buttonStyle(.borderless).disabled(ordinal<=1)
                            .accessibilityLabel("上一记录点").accessibilityIdentifier("history.goal.previous")
                        Spacer()
                        TextField("记录点序号",text:$number).multilineTextAlignment(.center)
                            .keyboardType(.numberPad).frame(maxWidth:100)
                            .onChange(of:number) { _,n in
                                if let v=Int(n), v>0, v<=samples.count { ordinal=v }
                            }.accessibilityIdentifier("history.goal.number")
                        Text("/ " + String(samples.count)).foregroundStyle(.secondary)
                        Spacer()
                        Button { step(1) } label:{ Image(systemName:"chevron.right") }
                            .buttonStyle(.borderless).disabled(ordinal>=samples.count)
                            .accessibilityLabel("下一记录点").accessibilityIdentifier("history.goal.next")
                    }.monospacedDigit()
                    if valid,previewOrdinal==ordinal,let preview {
                        let p = preview.point
                        LabeledContent(L("存档局部坐标"),value:String(format:"%.1f, %.1f, %.1f m",p.x,p.y,p.z))
                        if preview.gapBefore { Label("此点之前有记录中断",systemImage:"exclamationmark.triangle") }
                    }
                } header:{ Text("选择已保存的记录点") } footer:{
                    Text(hasMap ? "选择目的地不等于当前位置已定位。需在已保存地图处完成匹配。" : "没有保存的场景地图。可选择目的地，但当前位置和方向不可用。")
                        .accessibilityIdentifier("history.goal.availability")
                }
                Section {
                    Button { choose(ordinal-1); dismiss() } label:{ Label("设为返回目的地",systemImage:"flag") }
                        .disabled(!valid || preview == nil || previewOrdinal != ordinal).accessibilityIdentifier("history.goal.set")
                    Button { choose(nil); dismiss() } label:{ Label("清除目的地选择",systemImage:"xmark.circle") }
                        .accessibilityIdentifier("history.goal.clear")
                }
            }.task(id:ordinal) {
                let i=ordinal-1, source=samples
                preview=nil
                let value=await Task.detached(priority:.userInitiated) { source.sample(i) }.value
                guard !Task.isCancelled, ordinal==i+1 else { return }
                preview=value
                previewOrdinal=i+1
            }.navigationTitle("选择返回目的地")
             .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
    private func step(_ delta:Int) {
        ordinal=min(samples.count,max(1,ordinal+delta)); number=String(ordinal)
    }
}
