# frozen_string_literal: true

require "caustics"

SCENE = Caustics::Scene.build do
  camera from: [0, 2, 9.2], to: [0, 2, 0], fov: 32
  background sky: false
  white = lambertian([0.73, 0.73, 0.73])

  quad a: [-2, 0, 2], b: [2, 0, 2], c: [2, 0, -2], d: [-2, 0, -2], material: white
  quad a: [-2, 4, -2], b: [2, 4, -2], c: [2, 4, 2], d: [-2, 4, 2], material: white
  quad a: [-2, 0, -2], b: [2, 0, -2], c: [2, 4, -2], d: [-2, 4, -2], material: white
  quad a: [-2, 0, 2], b: [-2, 0, -2], c: [-2, 4, -2], d: [-2, 4, 2], material: lambertian([0.65, 0.05, 0.05])
  quad a: [2, 0, -2], b: [2, 0, 2], c: [2, 4, 2], d: [2, 4, -2], material: lambertian([0.12, 0.45, 0.15])
  quad a: [-0.6, 3.98, -0.6], b: [0.6, 3.98, -0.6], c: [0.6, 3.98, 0.6], d: [-0.6, 3.98, 0.6], material: diffuse_light([15, 13, 10])

  sphere center: [-0.8, 0.8, -0.6], radius: 0.8, material: metal([0.9, 0.85, 0.7], fuzz: 0.1)
  sphere center: [0.9, 0.6, 0.6], radius: 0.6, material: lambertian([0.2, 0.4, 0.8])
end
