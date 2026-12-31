import SwiftUI

struct DetailLoadingView:View {
    let record:MeetingRecord
    let error:String?
    var retry:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            Text(record.title).font(.system(size:26,weight:.semibold)).lineLimit(2)
            HStack(spacing:8) {
                Text(record.project);Text("·");Text(record.dateLabel);Text("·");Text(clockString(record.duration))
            }.font(.caption).foregroundStyle(.secondary)
            HStack(spacing:10) {
                if let error {
                    Image(systemName:"exclamationmark.circle").foregroundStyle(.secondary)
                    VStack(alignment:.leading,spacing:4) {
                        Text("暂时无法读取这条录音").font(.callout.weight(.medium))
                        Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Spacer();Button("重试",action:retry)
                } else {
                    ProgressView().controlSize(.small)
                    Text("正在读取转写与纪要…").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            }.padding(20).frame(minHeight:78)
                .background(.quaternary.opacity(0.25),in:RoundedRectangle(cornerRadius:DesignTokens.Radius.panel))
            if error == nil {
                VStack(alignment:.leading,spacing:16) {
                    Text("转写内容").font(.callout.weight(.medium))
                    ForEach(0..<3,id:\.self) { _ in
                        VStack(alignment:.leading,spacing:9) {
                            Text("发言人 · 00:00").font(.caption)
                            Text("正在读取这段会议内容，转写文字即将显示。")
                            Text("录音和会议纪要保存在本地资料库。")
                        }.font(.body)
                    }
                }.redacted(reason:.placeholder).accessibilityHidden(true).padding(.top,10)
            }
            Spacer(minLength:0)
        }.padding(.horizontal,30).padding(.top,22).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(Color(nsColor:.textBackgroundColor))
    }
}
