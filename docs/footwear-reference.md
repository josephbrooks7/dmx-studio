# Footwear anatomy and physics — reference (from Joseph, 2026-11-30)

Source: DMX_Studio_Footwear_Anatomy_and_Physics.pdf.

```
 01 / System purpose and anatomical foundation
 DMX Studio | Technical reference for Claude
 Adult character creator, footwear assets, garment layering, animation and stage performance. Applies to
 male and female characters and all supported body shapes. The following is an engineering specification
 and qualitative realism guide, not a clinically validated biomechanical dataset.

 Non-negotiable rule: the shoe is hollow
 A shoe is a separate constructed object with an empty cavity when unworn. A complete human foot occupies
 that cavity when worn. Never replace the foot with a shoe-shaped stump or connect a pant leg directly to a
 shoe. Preserve complete feet even if hidden for rendering optimization. Removing footwear must reveal a
 valid foot or sock without rebuilding the body.

 Anatomy
 Model individual toes and toenails, ball of foot, metatarsal region, arch, instep, heel pad, Achilles tendon,
 medial and lateral malleoli (ankle bones), shin and calf transition, and dorsal tendons. The outer ankle bone
 generally sits lower and farther back than the inner one. Avoid cylindrical ankles, abrupt seams, and identical
 mirrored anatomy where asymmetry is intended.

 Body variation
 Foot length, width, arch height, instep girth, heel width, ankle circumference and calf circumference should
 be adjustable independently, with plausible defaults linked to overall proportions. Do not assume all male or
 female feet share one shape. Support left/right variation and different toe patterns.

 Layer hierarchy
 Body and foot > optional sock or hosiery > footwear interior and shell. Pants interact with the leg, sock and
 footwear according to whether they are tucked in or worn outside. Layer ordering is local: a boot shaft may
 surround tucked trousers, while untucked trousers surround the shaft.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                               1
 02 / Foot and ankle articulation
 Joint mechanics
 Use an ankle joint near the malleoli, a subtalar movement approximation, a forefoot bend at the
 metatarsophalangeal joints, and toe controls. Dorsiflexion raises the foot toward the shin; plantarflexion
 points it downward. Inversion and eversion tilt the sole inward and outward. Allow toe extension at push-off,
 toe flexion, arch deformation and subtle heel-pad compression.

 Neutral and loaded states
 An unloaded foot may relax into a different shape than a weight-bearing foot. Under load the arch may lower,
 the forefoot may widen and soft tissue may spread. Use small corrective shapes rather than extreme scaling.
 The Achilles contour and ankle folds change with flexion.

 Rig and animation
 Maintain continuous skinning from calf through ankle and foot. Use separate heel and forefoot contact
 markers, ankle rotation, toe joints and corrective blend shapes. Avoid a rigid foot rotating through a shoe
 sole. Footwear should restrict motion according to construction, not eliminate all foot articulation.

 Shoes on versus off
 With shoes removed, lower the supported body root to the barefoot ground-contact solution and recompute
 pant drape. With socks only, maintain near-barefoot contact geometry while allowing fabric coverage and slip
 behavior. When footwear is equipped, solve foot placement relative to the insole, then align footwear contact
 surfaces to the ground.

 Movement checks
 Inspect standing, ankle flexion, tiptoe, heel strike, toe-off, seated dangling feet and crossed legs. Check
 ankle folds and tendon contours from front, side and rear; verify toes and heel remain intact when all layers
 are removed.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                             2
 03 / Internal and external shoe construction
 Interior cavity
 Build a last-shaped interior with a real opening, toe-box cavity, heel cup, instep volume and lining. A shoe
 last is the form used to shape footwear, not an object remaining inside a worn shoe. Interior geometry should
 be visible in an unworn shoe and through openings where appropriate.

 Sole assembly
 The sockliner or removable insole is the foot-contact surface. A structural insole may sit beneath it. A
 midsole provides cushioning or structure in many shoes; the outsole contacts the floor and includes tread or
 a smooth finish. Some dress shoes use a welt, fillers and stacked heel layers. A shank may support the
 midfoot in structured shoes and heels. Not every shoe has every layer.

 Upper construction
 The vamp covers the forefoot/instep; quarters form the sides and rear; the toe cap may reinforce the toe;
 heel counter stabilizes the back; lining faces the foot; collar defines the opening. Model seams, stitching,
 edge binding, overlays, pull tabs, perforations and material thickness as appropriate.

 Closures and laces
 Model eyelets or loops, lace paths with alternating crossings, aglets, knots and loose ends. The tongue sits
 under laces and over the instep. Lace tension draws the facing together, compresses the tongue and
 changes upper fit. Do not place laces inside the foot. Zippers, buckles, elastic gussets, hook-and-loop straps
 and slip-on openings need distinct fit behavior.

 Contact and clearance
 Heel seats in heel cup; arch aligns to insole; toes occupy toe box; instep sits under upper/tongue. Use
 interior collision proxies and allow small nonvisible numerical tolerances without visible penetration. Do not
 fill the cavity with a solid mesh. Keep the sole thick enough to read as construction, not a paper-thin surface.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                                3
 04 / Footwear categories and material behavior
 Sneakers and athletic shoes
 Low, mid and high tops: rubber outsole, tread, foam midsole, mesh/leather/synthetic upper, eyelets, laces,
 padded tongue, collar, heel counter and sockliner. Forefoot flexes, foam compresses slightly, mesh wrinkles
 and laces maintain tension. Low tops expose ankle; high tops surround more of the joint.

 Dress shoes: Oxfords, Derbies, loafers
 Leather or synthetic upper, lining, toe box, vamp, quarters, heel counter, insole, outsole, heel block and
 possible welt/shank. Oxfords have closed lacing; Derbies have open lacing; loafers generally have no laces
 and a larger opening. Firmer construction produces localized vamp creases. Loafers may expose more
 instep and ankle.

 Boots
 Include shaft, shaft lining, ankle bend region, toe box, outsole, heel, closure and pull tabs as applicable.
 Chelsea boots use elastic gussets; lace-up or zip boots have different opening behavior. Shaft height and
 circumference determine whether pants tuck inside or drape outside. Leather can crease at ankle; rigid
 shafts limit motion.

 Flats, sandals and open shoes
 Ballet flats expose much of the instep and have thin flexible soles. Sandals use straps and exposed footbed;
 toes and heel may remain visible. Model strap contact, attachment points, buckles and realistic gaps. Slides
 may allow heel lift relative to the footbed.

 Heeled shoes
 Pumps, stilettos, block heels, wedges, platforms, slingbacks and heeled boots use a raised heel seat and
 sloping footbed. Include heel shaft/block, heel tip, outsole, shank where applicable, toe box or open forefoot,
 upper and straps. A platform under the forefoot reduces the effective heel rise compared with an equally tall
 non-platform heel.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                               4
 05 / Socks and skin exposure
 Four supported states
 Barefoot: full skin and anatomy visible. Socks only: fabric covers the selected regions with the foot retained
 underneath. Shoes without socks: skin touches the lining and may show at openings. Shoes with socks: the
 sock occupies space between skin and lining and may be hidden or visible.

 Sock types
 No-show liners cover foot with a low opening and may peek at heel. Ankle socks terminate around the ankle;
 quarter socks extend slightly above it; crew socks cover lower calf; over-the-calf and knee-high socks extend
 farther. Hosiery may be very thin and partly transparent. Support cuff folds, ribbing and material opacity.

 Fit and movement
 Socks conform to toes, heel, arch, instep and ankle. Add stretch around circumference, compression under
 footwear collar, ankle wrinkles during dorsiflexion and heel/instep tension during plantarflexion. Avoid
 painted-on socks where cuff thickness or folds should be visible. Do not show sock geometry through closed
 shoe uppers.

 Illustrative starting parameters
 Closed casual shoe toe allowance: approximately 8-15 mm, adjusted for style and fit. Thin sock thickness:
 0.5-1.5 mm; medium: 1-3 mm; thick cushioned: 3-5 mm before compression. Sneaker outsole/sole assembly
 height may be roughly 15-40 mm; chunky platform styles may reach 40-80 mm or more. These are
 adjustable design seeds, not universal manufacturing standards.

 Visibility calculation
 Calculate exposed skin and sock regions using the actual collar opening, sock cuff surface, pant hem and
 current pose. A no-show sock is not automatically invisible in every shoe. A long sock may remain hidden
 under full-length trousers until the hem rises during sitting or movement.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                              5
 06 / Pants, ankles and shoe openings
 Anatomical continuity
 The ankle rises continuously from the foot through the shoe opening into the lower leg and pants. An
 exposed region should show ankle bones, tendon shape or sock fabric, never a gap or detached mesh. The
 pant leg is also hollow and surrounds the leg rather than replacing it.

 Pant cuts and hems
 Cropped trousers stop above the ankle or collar; tapered and skinny pants closely follow the lower leg;
 straight legs may rest on the vamp; wide and flared legs can obscure the shoe. Cuffed jeans have folded
 fabric thickness and stiffness. Long hems may stack, break or pool depending on material and shoe height.

 Boot layering
 Tucked pants fit inside the shaft if their fabric volume and ankle circumference permit. Compress and fold the
 fabric locally. Untucked pants must clear the shaft exterior; narrow hems may catch at the top rather than
 magically pass through it. Wide hems can drape around the boot. Provide a user-selectable tuck state and
 warn when fit is incompatible.

 Shoes off
 Removing shoes reduces ground clearance and may allow long hems to touch the floor or cover the foot. Do
 not shorten pants automatically unless the user changes the garment length. Sock-only and barefoot states
 should retain their own contact and drape behavior.

 Dynamic visibility
 During seated knee flexion, leg lifts, lunges and walking, hems may move upward relative to the ankle,
 revealing skin or socks. During standing they settle. Fabric stiffness, friction, garment ease, gravity, ankle
 shape and collar geometry determine the result; do not use a fixed visibility switch.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                              6
 07 / Heel height, stance and whole-body appearance
 Geometry and balance
 Effective heel rise is the vertical difference between heel and forefoot support surfaces, not simply advertised
 heel height. Model the actual curved footbed and support locations. A raised heel typically increases ankle
 plantarflexion and forefoot loading. A broad block or wedge heel offers a different contact footprint from a
 stiletto.

 Foot and lower leg
 Elevated heels change the foot angle, Achilles contour and calf muscle shape. The instep may appear more
 arched and the leg line visually longer. Avoid forcing toes downward through the toe box; the forefoot must
 align with the sloped footbed and toe region. Do not permanently lengthen bones or enlarge muscles.

 Knees, hips and torso
 The body may compensate using knee flexion, hip positioning, pelvic rotation, trunk inclination and altered
 muscle activity. Pelvic tilt and lumbar curvature responses vary by wearer, heel geometry and task; do not
 universally force an arched back or protruding buttocks. Use optional stylized poses separately from
 biomechanical balance corrections.

 Footwear-specific appearance
 Bare feet are near neutral when standing. Flat sneakers add sole elevation and may look bulky; dress shoes
 often have modest heel lift and a structured silhouette. Platforms raise overall height while potentially
 keeping a smaller foot angle. High heels can alter apparent leg length, calf definition and overall stance. Any
 adult character can wear any supported footwear.

 Gait and ground contact
 Adapt stride length, foot placement, cadence, heel-to-forefoot transfer and balance to footwear. A narrow
 heel requires more precise contact than a broad sole. High-heel walking often uses shorter steps, but
 performer skill and style matter. Solve center of mass over the support area for static poses; use dynamic
 balance for movement.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                                7
 08 / Stage performance and motion scenarios
 Standing and weight shifts
 Support neutral stance, asymmetric hip shifts, one foot forward, wide stance and relaxed knees. Maintain
 ground contact on the loaded foot. Apply sole or heel compression only where material supports it. Keep
 unloaded foot motion natural.

 Walking and dancing
 Use heel strike, midstance and toe-off as appropriate; dance may use forefoot contacts, pivots, slides, kicks
 and rapid direction changes. Sneakers flex at forefoot; dress shoes crease at vamp; stiff boots restrict ankle
 motion. High heels need footwear-specific animations, contact constraints and balance adjustments.

 Musicians
 Guitarists and bassists may widen stance or rest one foot on a monitor. Singers may lean, crouch or step
 forward. Keyboardists may stand or sit and operate pedals; drummers use repeated ankle and forefoot
 motion on pedals. Preserve realistic shoe-to-pedal contact and adjust pant folds with ankle motion.

 Sitting, kneeling and stage props
 Seated pants often rise at the ankle as knees bend. Kneeling may flex the forefoot and compress the toe
 box; a heel may lift. Support stage risers, steps and monitor wedges with actual contact surfaces. Prevent
 footwear or toes from sinking through geometry.

 Material response
 Leather forms localized folds; mesh and knit uppers stretch more; rubber soles bend at designed flex zones;
 rigid heel structures remain stable. Socks wrinkle and pant hems swing or catch. Tie movements to pose,
 load and material rather than repeating an identical crease animation for every shoe.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                              8
 09 / Implementation architecture and validation
 Asset metadata
 Store shoe type, internal cavity dimensions, left/right variants, foot length and width range, collar opening,
 heel and forefoot support heights, heel contact area, insole curve, closure type, upper stiffness, flex zones,
 sole compression, sock allowance and boot shaft dimensions. Store pant hem length, circumference, cuff
 construction, fabric and tuck mode. Use consistent units and coordinate conventions.

 Equip pipeline
 1. Retain full body and foot meshes. 2. Fit sock if enabled. 3. Select shoe size and align heel, ball and insole
 landmarks. 4. Solve ankle angle and root elevation. 5. Fit upper, closures and collar. 6. Apply pant layering
 and collision. 7. Update foot IK and pose correctives. 8. Recompute visibility and rendering masks. Reverse
 the process when removing shoes.

 Real-time performance
 Use simplified interior collision proxies, capsule or signed-distance fields, local corrective shapes and
 precomputed fit maps. Use cloth simulation only where needed. Hidden body faces may be culled
 non-destructively for performance; restore them instantly when layers change. Keep visible interior lining for
 unworn shoes and open footwear. Use levels of detail without changing fit landmarks.

 Acceptance tests
 Test male and female adult bases with multiple foot widths, ankle sizes and body heights. Cross-test
 barefoot, socks only, shoes sockless and shoes with socks; low tops, high tops, dress shoes, boots, flats,
 sandals and heels; cropped, skinny, straight and wide pants; tucked and untucked states. Inspect front, side,
 rear, top and underside views in standing, walking, crouching, sitting, dancing and pedal poses.

 Release gate
 No missing feet, floating heels, skin through closed uppers, socks through shoe walls, broken ankle seams,
 pant penetration, unstable high-heel ground contact or lace clipping. Verify shoe removal, sock removal and
 rapid equipment changes. Treat numeric defaults as tunable starting values; validate against actual asset
 measurements and reference motion before production release.




DMX STUDIO / CHARACTER SYSTEMS / TECHNICAL REFERENCE                                                                9
```
