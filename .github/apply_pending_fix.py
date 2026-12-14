from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
views = root / "Views.swift"
text = views.read_text()
old = '''    /// 页面上这块图的真实比例：虚线框按它显示，几行几张都算得出来
    private var displayAspect: Double {
        let n = max(1, page.entries.first(where: { $0.id == entryID })?.imageNames.count ?? 1)
        let tileW: CGFloat = n == 1 ? width : (n == 2 ? (width - 2) / 2 : (width - 4) / 3)
        return max(0.2, Double(tileW / 160))
    }
'''
new = '''    /// 单张图在页面上的真实显示比例：按它所在行的实际图片数计算。
    /// 例如第 4 张独占一行时是整行宽矩形，不会误用 3 列图的窄比例。
    private func displayAspect(for name: String) -> Double {
        let names = page.entries.first(where: { $0.id == entryID })?.imageNames ?? []
        guard let index = names.firstIndex(of: name) else {
            return max(0.2, Double(width / 160))
        }
        let rowStart = (index / 3) * 3
        let rowCount = min(3, names.count - rowStart)
        let tileW: CGFloat = rowCount == 1 ? width : (rowCount == 2 ? (width - 2) / 2 : (width - 4) / 3)
        return max(0.2, Double(tileW / 160))
    }
'''
changed = False
if old in text:
    text = text.replace(old, new)
    changed = True
old_call = 'ImageCropSheet(imageName: cropSourceName, displayAspect: displayAspect) { img in'
new_call = 'ImageCropSheet(imageName: cropSourceName, displayAspect: displayAspect(for: cropName ?? cropSourceName)) { img in'
if old_call in text:
    text = text.replace(old_call, new_call)
    changed = True
views.write_text(text)

project = root / "project.yml"
ptext = project.read_text()
if 'CURRENT_PROJECT_VERSION: "47"' in ptext:
    ptext = ptext.replace('CURRENT_PROJECT_VERSION: "47"', 'CURRENT_PROJECT_VERSION: "48"')
    changed = True
project.write_text(ptext)

if changed:
    subprocess.run(["git", "config", "user.name", "github-actions[bot]"], check=False)
    subprocess.run(["git", "config", "user.email", "41898282+github-actions[bot]@users.noreply.github.com"], check=False)
    subprocess.run(["git", "add", "Views.swift", "project.yml"], check=False)
    subprocess.run(["git", "commit", "-m", "修复单张图片显示区域比例 [skip ci]"], check=False)
    subprocess.run(["git", "push"], check=False)
    print("Applied and committed source fix")
else:
    print("Source fix already present")
