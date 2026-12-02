## Contributing to OzoneUV

Thank you for your interest in contributing to OzoneUV, our independent, deterministic UV unwrapping tool. 
All kinds of contributions are welcome, including bug reports, algorithmic improvements, performance optimizations, documentation, language translations and testing. 

We want to keep OzoneUV pratical, predictable and reliable for real-world 3D workflows. 

## Before Contributing

For significant changes please open an issue to discuss the proposed approach. This helps to avoid duplicate work and ensures that potential changes align with the projects direction. 
For smaller fixes, documentation improvements and straightforward bug fixes feel free to submit a pull request directly. 

## Reporting bugs

When reporting bugs, please include as much of the following information as possible: 
- What is the problem? A short description suffices.
- How can the problem be reproduced? Step by step is preferable.
- What behavior did you expect and what actually happened?
- Which operating system are you using?
- On which hardware are you using OzoneUV (Architecture, e.g. "Intel x64" or "AMD x64" or "ARMv7" or "Apple Silicon".
  when making bug reports about Apple hardware, build year of the device may help determine architecture, e.g. "Intel Mac" vs. "Apple Silicon"). 
- Which input file format (OBJ, FBX, GlTF, etc) did you use?
  If possible, although not required, access to the file itself may help with fixing the bug.
- How did you invoke OzoneUV? Relevant settings or command-line arguments.

For UV-related issues screenshots of the model, seams, UV layout and stretch visualization may be particularly helpful. 
Please ensure that any attached models or textures can be shared publicly. 

## Documentation and translation

Improvements to documentations are always welcome. 

Translations are also welcome. If you want to contribute or improve a language, please refer to `docs/translating.md` for the translation workflow. 
You might want to use [poedit](https://poedit.com), available on [GitHub](https://github.com/vslavik/poedit) for translation work.  

## Suggesting features

Feature suggestions are welcome. Please describe: 
- The problem you are trying to solve.
- Your proposed solution.
- Why it would be useful.
- Any relevant examples from existing 3D workflows or tools.

Not every feature will be incorporate into stock OzoneUV, as OzoneUV aims to remain local, deterministic and predictable.
OzoneUV does expose a plugin ABI (although this still needs some work), so features that aren't incorporated into the main software can be made as a plugin instead. 

## Development Setup
OzoneUV is mainly written in the [Odin Programming Language](https://odin-lang.org), with few exceptions in C (see the `third_party` directory).
Thus you will need: 
- A recent Odin compiler (OzoneUV was developed with `dev-2026-10-nightly:84bc3fc`)
- C & C++ compilers (`MSVC` on Windows or an appropriate compiler on Linux using `clang` as linker, as this is what Odin uses). 
- On Linux, the X11 development libraries (Debian/Ubuntu: `libx11-dev`, Fedora:  `libx11-devel`)
Note: On Linux, you may have to export `raylib` and the `odin` compiler to `$PATH`.

## Building
On Windows: 
Run `build_release.bat`

On Linux (and possibly MacOS, although untested): 
Run `./build.sh`

To build dependencies on Linux and MacOS:
Run `./build_deps.sh`

For additional information see the `README.md` file. 

## Testing
Please test your changes __before__ submitting a pull request. 
At minimum run the built-in self-test:
`./out/OzoneUV --selftest`

On Windows run the equivalent self-test using your built executable. 
Depending on the nature of your changes also test: 
- Loading and saving representative 3D models
- UV generation with different mesh topologies, e.g.: Optimized human made, Photogrammetry scan, GenAI (which aren't great topology wise and thus a good test case)
- Seam placement and chart packing
- Mirrored and stacked geometry
- Different texture resolution and padding settings
- CLI behavior, if affected
- GPU and CPU execution where relevant
- GUI responsiveness

## Determinism

Deterministic output is an important design goal of OzoneUV. 
Changes to algorithms, geometry processing, chart packing or UV generation should preserve deterministic behavior wherever possible. 
If a change intentionally affects UV results, please explain why and provide examples. 

## Code contributions
Generally: 
- Follow existing coding style and conventions
- Keep changes focused and avoid unrelated refactoring (currently I am working on a shared library between OzoneUV/TileIT and another project)
- Prefer straightforward solutions over unnecessary complexity
- Avoid introducing additional dependencies without good reason
- Consider performance and memory usage, particularly for large meshes
- Preserve existing file format compatibility wherever possible
- Update relevant documentation when changing user-facing behavior (or just in general, it's just good practice!)

OzoneUV deliberately does not use machine-learning based UV unwrapping approaches in order to remain a deterministic & local alternative. 
Please keep that in mind when proposing new functionality. Again, nothing stops you from adding such features as a plugin outside the main software. 

## Other contributions
To test determinism it would be great to compile and run OzoneUV (and the `--selftest`) on a variety of different hardware and software. 
OzoneUV technically does not need a GPU to run. It would be interesting (and impressive) to see OzoneUV running on more "exotic" hardware,
such as Raspberry Pi or other Single-Board Computers, old computers (up to a point, certain CPU instructions must exist), different operating systems
(MacOS compilation & test have not yet been conducted for lack of such hardware, Free/Net/OpenBSD...), etc. 

It would be particularly impressive to see OzoneUV on a Raspberry Pi that runs on the [Haiku Operating System](https://www.haiku-os.org) while maintaining
determinism. Unlikely, though. 

## Pull requests
When submitting a pull request: 
- Provide a clear description of what changed
- Explain what problem the change addresses, and how it is addressed
- Include steps to reproduce or verify the change (where applicable)
- Mention any relevant issues
- Include screenshots or example output for GUI or visual changes
- Confirm that the relevant tests have been ran.

Keep pull requests reasonably small and focused where possible. 
Pull requests may be reviewed, discussed, or adjusted before being merged. 

## License
By contributing to OzoneUV, you agree that your contributions will be distributed under the project's existing MIT license. 
Please ensure that you have the right to submit any code, assets, models or other materials included in your contribution. 

Thank you for your interest in improving OzoneUV. Every useful bug report, test case, documentation improvement and code contribution will help to make the project better!
  
