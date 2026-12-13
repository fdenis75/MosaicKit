import UniformTypeIdentifiers
let t = UTType(filenameExtension: "mosaic")
print(t?.identifier ?? "nil", t?.conforms(to: .jpeg) ?? false, t?.conforms(to: .image) ?? false)
